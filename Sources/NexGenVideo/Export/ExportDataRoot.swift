import Foundation
import NexGenEngine

enum ExportDataRoot {
    static func resolve(in home: URL) throws -> URL {
        let declaration = try ProjectPackGate.captureMutationDeclaration(projectURL: home)
        if let root = DataRootResolver.dataRoot(of: home) { return root }
        guard declaration.packName == nil, declaration.binding == nil, declaration.productionContract == nil,
              ProjectIdentity.existingUUID(for: home) != nil else { throw unavailable() }
        guard try holdsNoProduction(home) else { throw unavailable() }
        return home.appendingPathComponent(DataRootResolver.pipelineDirname, isDirectory: true)
    }

    /// True when the project has no production files: its pipeline folder is missing, empty, or holds only exports.
    static func holdsNoProduction(_ home: URL) throws -> Bool {
        let fm = FileManager.default
        for base in [home, home.appendingPathComponent(DataRootResolver.pipelineDirname)] {
            for name in [PipelineLayout.projectFile, PipelineLayout.gatesFile, PipelineLayout.briefFile,
                         ScriptV1.currentPath, StoryboardV2.currentPath, ShotPlanningDraftV1.currentPath] {
                let path = base.appendingPathComponent(name)
                if fm.fileExists(atPath: path.path) || (try? fm.destinationOfSymbolicLink(atPath: path.path)) != nil {
                    return false
                }
            }
        }
        let root = home.appendingPathComponent(DataRootResolver.pipelineDirname, isDirectory: true)
        if fm.fileExists(atPath: root.path) || (try? fm.destinationOfSymbolicLink(atPath: root.path)) != nil {
            let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { return false }
            let names = try fm.contentsOfDirectory(atPath: root.path).filter { !$0.hasPrefix(".") }
            return names.allSatisfy { $0 == "delivery" }
        }
        return true
    }

    static func metadata(in root: URL) throws -> ProjectMeta {
        let home = root.lastPathComponent == DataRootResolver.pipelineDirname
            ? root.deletingLastPathComponent() : root
        guard try resolve(in: home).standardizedFileURL == root.standardizedFileURL else { throw unavailable() }
        if DataRootResolver.dataRoot(of: home) != nil {
            return try YAMLArtifactStore(dataRoot: root).load(ProjectMeta.self, at: PipelineLayout.projectFile)
        }
        guard let id = ProjectIdentity.existingUUID(for: home) else { throw unavailable() }
        return ProjectMeta(project: id, mode: .generic)
    }

    private static func unavailable() -> ToolError {
        ToolError("The project's production data is missing or unreadable. Restore it before exporting.")
    }
}
