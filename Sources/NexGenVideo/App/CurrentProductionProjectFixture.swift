import Foundation
import NexGenEngine

@MainActor
enum CurrentProductionProjectFixture {
    static func create(at package: URL, name: String) throws -> URL {
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try JSONEncoder().encode(Timeline()).write(to: package.appendingPathComponent(Project.timelineFilename))
        try JSONEncoder().encode(MediaManifest()).write(to: package.appendingPathComponent(Project.manifestFilename))
        try JSONEncoder().encode(GenerationLog()).write(to: package.appendingPathComponent(Project.generationLogFilename))
        _ = try ProjectIdentity.uuid(for: package)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: package)
        let dataRoot = try ProjectScaffold.initProject(home: package, name: name, mode: .generic,
            extraDirs: PackCatalog.projectDirs(activePack: nil))
        guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: nil,
            expectedProductionContract: .current), workflow.isProductionV2 else {
            throw GateBlocked("The fixture did not resolve the current production workflow.")
        }
        try PhaseContractRuntime.initializeWorkflowStateIfNeeded(dataRoot: dataRoot, workflow: workflow)
        return dataRoot
    }
}
