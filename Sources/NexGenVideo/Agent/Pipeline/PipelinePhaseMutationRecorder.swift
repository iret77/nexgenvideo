import Foundation
import NexGenEngine

enum PipelinePhaseMutationRecorder {
    static func record(
        phase: String,
        dataRoot: URL,
        captureLineage: Bool,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?
    ) throws {
        let packName: String?
        do {
            packName = try ProjectPackGate.requireMutation(
                projectURL: FrameInventory.projectHome(of: dataRoot),
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
        } catch {
            throw ToolError(error.localizedDescription)
        }
        let registry = PackCatalog.registry(activePack: packName)
        guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract) else {
            throw ToolError("This project has no production pipeline. Start a production in the app first.")
        }
        let order = try PhaseContractRuntime.order(workflow: workflow)
        guard let index = order.firstIndex(of: phase) else {
            throw ToolError("The pipeline has no registered phase named '\(phase)'.")
        }
        let lineageSnapshot: PhaseLineageSnapshot?
        let lineageFailure: String?
        let provider = try PhaseContractRuntime.lineageProvider(workflow: workflow, phase: phase, registry: registry)
        if captureLineage, let provider {
            do {
                lineageSnapshot = try provider(dataRoot)
                lineageFailure = nil
            } catch {
                lineageSnapshot = nil
                lineageFailure = error.localizedDescription
            }
        } else {
            lineageSnapshot = nil
            lineageFailure = nil
        }
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates: Gates
        do {
            gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        } catch {
            throw ToolError(
                "Couldn't read gates.yaml. Repair or restore the project before continuing: \(error.agentMessage)"
            )
        }
        let affected = order[index...]
        // A pending gate carries no approval to invalidate.
        if affected.contains(where: { gates.get($0).state != .pending }) {
            do {
                _ = try GatesOperations.rewindTo(
                    &gates,
                    target: phase,
                    order: order
                )
                _ = try ProjectPackGate.requireMutation(
                    projectURL: FrameInventory.projectHome(of: dataRoot),
                    declaredPack: declaredPack,
                    declaredBinding: declaredBinding,
                    declaredProductionContract: declaredProductionContract
                )
                try store.save(gates, to: PipelineLayout.gatesFile)
            } catch {
                throw ToolError(
                    "The artifact changed, but its gate chain could not be invalidated: \(error.agentMessage)"
                )
            }
        }
        if let lineageFailure {
            throw ToolError(
                "The artifact changed, but its verified input lineage could not "
                    + "be recorded: \(lineageFailure)"
            )
        }
        do {
            if let lineageSnapshot {
                _ = try ProjectPackGate.requireMutation(
                    projectURL: FrameInventory.projectHome(of: dataRoot),
                    declaredPack: declaredPack,
                    declaredBinding: declaredBinding,
                    declaredProductionContract: declaredProductionContract
                )
                try PipelineLineageStore.record(
                    phase: phase,
                    snapshot: lineageSnapshot,
                    dataRoot: dataRoot
                )
            }
        } catch {
            throw ToolError(
                "The artifact changed, but its verified input lineage could not "
                    + "be recorded: \(error.agentMessage)"
            )
        }
    }
}
