import Foundation
import NexGenEngine

/// A Bible written by an earlier build gains the reference lineage with its approval. An approved Bible keeps its own.
enum PipelineBibleLineageUpgrade {
    static func save(_ gates: Gates, replacing previous: Gates, dataRoot: URL, declaredPack: String?,
                     declaredBinding: ProjectPackBinding?, declaredProductionContract: HostProductionContractBinding?,
                     write: () throws -> Void) throws {
        guard gates.get("bible").approved, !previous.get("bible").approved,
              !BibleReferenceLineageV1.isEnabled(dataRoot: dataRoot),
              let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
                  expectedProductionContract: declaredProductionContract) else { return try write() }
        let order = try PhaseContractRuntime.order(workflow: workflow)
        let registry = PackCatalog.registry(activePack: declaredPack)
        try add(phases: Array(order.drop { $0 != "bible" }), dataRoot: dataRoot, snapshot: { phase in
            try PhaseContractRuntime.lineageProvider(workflow: workflow, phase: phase, registry: registry)?(dataRoot)
        }, write: write)
    }

    /// Every phase from the Bible on whose recorded lineage is current stays current; an outdated one stays outdated.
    static func add(phases: [String], dataRoot: URL, snapshot: (String) throws -> PhaseLineageSnapshot?,
                    write: () throws -> Void) throws {
        let recorded = try PipelineLineageStore.loadIfPresent(dataRoot: dataRoot)?.phases ?? [:]
        let current = phases.filter { phase in
            guard let entry = recorded[phase], let now = try? snapshot(phase) else { return false }
            return entry.snapshot == now
        }
        guard current.contains("bible") else { return try write() }
        let paths = [BibleReferenceLineageV1.path, PipelineLayout.lineageFile, PipelineLayout.gatesFile]
        try ArtifactTransaction.perform(paths: paths.map { dataRoot.appendingPathComponent($0) }, dataRoot: dataRoot) {
            try BibleReferenceLineageV1.bytes.write(to: dataRoot.appendingPathComponent(BibleReferenceLineageV1.path), options: .atomic)
            for phase in current {
                guard let value = try snapshot(phase) else { continue }
                try PipelineLineageStore.record(phase: phase, snapshot: value, dataRoot: dataRoot)
            }
            try write()
        }
    }
}
