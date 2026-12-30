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
        guard ![home, home.appendingPathComponent(DataRootResolver.pipelineDirname)]
            .contains(where: { ProjectScaffold.holdsProductionFiles(in: $0) }) else { return false }
        let root = home.appendingPathComponent(DataRootResolver.pipelineDirname, isDirectory: true)
        if fm.fileExists(atPath: root.path) || (try? fm.destinationOfSymbolicLink(atPath: root.path)) != nil {
            let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { return false }
            let names = try fm.contentsOfDirectory(atPath: root.path).filter { !$0.hasPrefix(".") }
            guard names.allSatisfy({ $0 == "delivery" }) else { return false }
            return try names.isEmpty || holdsOnlyLocalFiles(root.appendingPathComponent("delivery", isDirectory: true))
        }
        return true
    }

    private static func holdsOnlyLocalFiles(_ folder: URL) throws -> Bool {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let values = try folder.resourceValues(forKeys: keys)
        guard values.isDirectory == true, values.isSymbolicLink != true,
              let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return false }
        for case let entry as URL in entries {
            if try entry.resourceValues(forKeys: keys).isSymbolicLink == true { return false }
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
