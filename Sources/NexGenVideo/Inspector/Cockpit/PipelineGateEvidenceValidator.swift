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
}
