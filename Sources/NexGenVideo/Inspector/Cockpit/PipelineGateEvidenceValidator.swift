import Foundation
import NexGenEngine

enum PipelineGateEvidenceValidator {
    nonisolated static func requireCurrent(
        phase: String,
        dataRoot: URL,
        requirement: EngineRegistry.GateRequirement?,
        workflow: HostWorkflowKey
    ) throws {
        try GateGuard.checkApprovable(
            phase: phase,
            dataRoot: dataRoot,
            requirement: requirement
        )
        if phase == "project_init" { return }
        guard let provider = try PhaseContractRuntime.lineageProvider(workflow: workflow, phase: phase,
            registry: PackCatalog.registry(activePack: workflow.packID)) else {
            throw PhaseContractError.registryMismatch("The production phase has no exact input lineage provider")
        }
        try PipelineLineageStore.requireCurrent(phase: phase, snapshot: provider(dataRoot), dataRoot: dataRoot)
    }

    /// Whether a failed check goes back to inputs that changed after the document was written, not to missing content.
    nonisolated static func inputsChanged(after error: any Error, phase: String, dataRoot: URL, workflow: HostWorkflowKey) -> Bool {
        if isChangedInput(error) { return true }
        do {
            guard phase != "project_init", let entry = try PipelineLineageStore.loadIfPresent(dataRoot: dataRoot)?.phases[phase],
                  let provider = try PhaseContractRuntime.lineageProvider(workflow: workflow, phase: phase,
                      registry: PackCatalog.registry(activePack: workflow.packID)) else { return false }
            return try provider(dataRoot).inputFingerprint != entry.inputFingerprint
        } catch { return isChangedInput(error) }
    }

    nonisolated private static func isChangedInput(_ error: any Error) -> Bool {
        if case ProductionPlanningError.stale = error { return true }
        if case ProjectLocalFileError.hashMismatch = error { return true }
        return false
    }
}
