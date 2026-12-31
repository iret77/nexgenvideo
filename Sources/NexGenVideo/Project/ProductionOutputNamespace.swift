import Foundation
import NexGenEngine

/// The folder names a production writes its new media under. Files that were in the project before the production
/// started are recorded once and never overwritten.
enum ProductionOutputNamespace {
    struct Record: Codable, Equatable, Sendable {
        let schema: String
        let id: String
        let protectedPaths: [String]
    }

    enum NamespaceError: LocalizedError {
        case unavailableProduction
        case unreadableProjectFiles
        case invalidOutput
        case changedSource
        case damagedRecord

        var errorDescription: String? {
            switch self {
            case .unavailableProduction: "The production workflow for new media isn't available in this project."
            case .unreadableProjectFiles: "The project's existing files couldn't be read."
            case .invalidOutput: "The path for new production media isn't valid."
            case .changedSource: "The media file changed while it was copied into the production."
            case .damagedRecord: "The project's record of its production output folder is damaged."
            }
        }
    }

    static let relativePath = "production-output-namespace.v1.json"
    private static let schema = "production-output-namespace/v1"
    private static let areas = ["production_design/refs", "production_design/lighting", "storyboard/sketches",
                                "bible", "frames", "renders", "execution/resources", "execution/blockout"]

    static func initialize(dataRoot: URL, workflow: HostWorkflowKey) throws {
        let home = FrameInventory.projectHome(of: dataRoot)
        let expectedPack = workflow.packID.flatMap { id in workflow.packVersion.flatMap {
            ProjectPackBinding(id: id, version: $0, projectSchema: workflow.projectSchema)
        } }
        guard try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: expectedPack,
            expectedProductionContract: workflow.packID == nil ? .current : nil) == workflow else {
            throw NamespaceError.unavailableProduction
        }
        let url = dataRoot.appendingPathComponent(relativePath)
        if FileManager.default.fileExists(atPath: url.path) { _ = try load(dataRoot: dataRoot); return }
        let record = Record(schema: schema, id: UUID().uuidString.lowercased(), protectedPaths: try existingFiles(home))
        try JSONArtifactStore(dataRoot: dataRoot).save(record, to: relativePath)
    }

    static func require(dataRoot: URL) throws {
        _ = try load(dataRoot: dataRoot)
    }

    static func outputPath(area: String, leaf: String, dataRoot: URL) throws -> String {
        guard areas.contains(area), isValidRelativePath(leaf) else { throw NamespaceError.invalidOutput }
        let path = area + "/" + (try load(dataRoot: dataRoot)).id + "/" + leaf
        try requireNewOutput(path, dataRoot: dataRoot)
        return path
    }

    static func namespacedNewOutput(_ path: String, dataRoot: URL) throws -> String {
        let record = try load(dataRoot: dataRoot)
        guard let area = areas.sorted(by: { $0.count > $1.count }).first(where: { path.hasPrefix($0 + "/") }),
              !path.hasPrefix(area + "/" + record.id + "/") else {
            try requireNewOutput(path, dataRoot: dataRoot)
            return path
        }
        return try outputPath(area: area, leaf: String(path.dropFirst(area.count + 1)), dataRoot: dataRoot)
    }

    static func isNamespacedOutput(_ path: String, area: String, dataRoot: URL) -> Bool {
        guard areas.contains(area), let record = try? load(dataRoot: dataRoot) else { return false }
        let prefix = area + "/" + record.id + "/"
        return path.hasPrefix(prefix) && isValidRelativePath(String(path.dropFirst(prefix.count)))
    }

    static func requireNewOutput(_ path: String, dataRoot: URL) throws {
        let destination = try outputLocation(path, dataRoot: dataRoot)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw NamespaceError.invalidOutput }
    }

    /// Copies `source` under a leaf that names its content. A copy an interrupted run left there is taken over once its hash matches; other bytes move aside.
    static func publishCopy(of source: URL, sha256: String, area: String, leaf: String, dataRoot: URL) throws -> String {
        guard areas.contains(area), isValidRelativePath(leaf) else { throw NamespaceError.invalidOutput }
        let path = area + "/" + (try load(dataRoot: dataRoot)).id + "/" + leaf
        let destination = try outputLocation(path, dataRoot: dataRoot)
        let files = FileManager.default
        let leftover = try files.fileExists(atPath: destination.path) ? FileDigest.sha256(of: destination) : nil
        if leftover == sha256 { return path }
        _ = try ProjectLocalFile.ensureDirectory((path as NSString).deletingLastPathComponent, dataRoot: dataRoot)
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: destination.deletingLastPathComponent(), create: true)
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appendingPathComponent(destination.lastPathComponent)
        try files.copyItem(at: source, to: copy)
        guard try FileDigest.sha256(of: copy) == sha256 else { throw NamespaceError.changedSource }
        if let leftover {
            // Its origin is unknown, so its bytes stay beside the output.
            let kept = "\(destination.deletingPathExtension().lastPathComponent).\(leftover.prefix(12)).\(destination.pathExtension)"
            _ = try files.replaceItemAt(destination, withItemAt: copy, backupItemName: kept, options: .withoutDeletingBackupItem)
        } else { try files.moveItem(at: copy, to: destination) }
        return path
    }

    private static func outputLocation(_ path: String, dataRoot: URL) throws -> URL {
        let record = try load(dataRoot: dataRoot)
        guard isValidRelativePath(path), areas.contains(where: { path.hasPrefix($0 + "/" + record.id + "/") }),
              !record.protectedPaths.contains(DataRootResolver.pipelineDirname + "/" + path) else { throw NamespaceError.invalidOutput }
        let destination = dataRoot.appendingPathComponent(path).standardizedFileURL
        guard destination.resolvingSymlinksInPath() == destination,
              (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) == nil else { throw NamespaceError.invalidOutput }
        return destination
    }

    private static func load(dataRoot: URL) throws -> Record {
        let data = try Data(contentsOf: ProjectLocalFile.resolve(relativePath, dataRoot: dataRoot))
        guard let record = try? JSONDecoder().decode(Record.self, from: data), record.schema == schema, let id = UUID(uuidString: record.id), id.uuidString.lowercased() == record.id,
              record.protectedPaths.allSatisfy(isValidRelativePath) else { throw NamespaceError.damagedRecord }
        return record
    }

    private static func isValidRelativePath(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix("/") && !value.contains("\\")
            && value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// The package's files in path order, listed without reading their content.
    private static func existingFiles(_ root: URL) throws -> [String] {
        let root = root.standardizedFileURL
        guard root.resolvingSymlinksInPath() == root else { throw NamespaceError.unreadableProjectFiles }
        let prefix = root.path + "/"
        var failure: Error?
        guard let enumerator = FileManager.default.enumerator(at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey], errorHandler: { _, error in failure = error; return false }) else {
            throw NamespaceError.unreadableProjectFiles
        }
        var files: [String] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard values.isSymbolicLink != true else { throw NamespaceError.unreadableProjectFiles }
            guard values.isRegularFile == true else { continue }
            let canonicalURL = url.standardizedFileURL
            guard canonicalURL.resolvingSymlinksInPath() == canonicalURL,
                  canonicalURL.path.hasPrefix(prefix) else { throw NamespaceError.unreadableProjectFiles }
            let path = String(canonicalURL.path.dropFirst(prefix.count))
            if !ProjectWorkingCopy.isPackageRuntimePath(path) { files.append(path) }
        }
        if let failure { throw failure }
        return files.sorted()
    }
}
