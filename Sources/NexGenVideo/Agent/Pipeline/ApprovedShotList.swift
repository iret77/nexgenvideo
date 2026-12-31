import Foundation
import NexGenEngine

enum ApprovedShotList {
    /// True while the Shot List is approved and unchanged since; anything unreadable counts as not approved.
    static func isCurrent(dataRoot: URL, workflow: HostWorkflowKey) -> Bool {
        do {
            let gates = try YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile)
            guard gates.get("shotlist").approved,
                  let lineage = try PhaseContractRuntime.lineageProvider(workflow: workflow, phase: "shotlist",
                    registry: PackCatalog.registry(activePack: workflow.packID)) else { return false }
            try PipelineLineageStore.requireCurrent(phase: "shotlist", snapshot: lineage(dataRoot), dataRoot: dataRoot)
            return true
        } catch { return false }
    }
}
