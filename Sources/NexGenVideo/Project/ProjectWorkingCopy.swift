import Darwin
import Foundation
import NexGenEngine

/// Owns the live Recovery copy that atomically replaces the package on Save.
enum ProjectWorkingCopy {
    private static let pipelineDir = DataRootResolver.pipelineDirname   // "pipeline"
    private static let completeSentinel = ".ngv-materialized"
    private static let dirtyMarker = ".ngv-dirty"
    private static let generationMarker = ".ngv-open-generation"
    private static let generationLock = NSRecursiveLock()
    private static let internalNames = Set([
        completeSentinel,
        dirtyMarker,
        generationMarker,
    ])

    static func isPackageRuntimePath(_ relativePath: String) -> Bool {
        if let top = relativePath.split(separator: "/").first, WorkingCopyCommit.isInternal(String(top)) { return true }
        return !relativePath.contains("/")
            && (internalNames.contains(relativePath) || relativePath.hasPrefix(".chat-"))
    }

    static func home(_ key: String) -> URL { AppPaths.workingCopy(projectId: key) }

    struct OpenResult: Sendable {
        let home: URL
        let recoveredUnsaved: Bool
        let generation: UUID
    }

    struct Checkpoint: Sendable {
        let timeline: Data
        let manifest: Data?
        let generationLog: Data?
        let thumbnail: Data?
        let chatSessionFiles: [(name: String, data: Data)]
        var editorState: Data? = nil
        /// `nil` leaves the stored preferences untouched.
        var modelPreferences: ProjectModelPreferences? = nil
    }

    /// Unsaved work whose last change can't be completed goes to the Trash whole, so the saved project stays usable.
    @discardableResult
    static func open(
        key: String,
        packageURL: URL?,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> OpenResult {
        let fm = FileManager.default
        let existing = home(key)
        if isComplete(existing, fm: fm),
           fm.fileExists(atPath: existing.appendingPathComponent(dirtyMarker).path) {
            do {
                try WorkingCopyCommit.finishInterrupted(in: existing)
            } catch let damage as WorkingCopyCommit.CommitError {
                let name = (packageURL?.deletingPathExtension().lastPathComponent ?? Project.defaultProjectName) + " (Unsaved Work)"
                do {
                    try setAside(key: key, named: name, keepsUnfinishedChange: true, trash: trash)
                } catch {
                    Log.project.error("damaged unsaved work couldn't be set aside: \(error.localizedDescription)")
                    throw damage
                }
                throw PersistError.unsavedWorkInTrash(name: name)
            }
            WorkingCopyCommit.removeLeftovers(in: existing)
            guard let packageURL else { throw PersistError.recoveredFormatMismatch }
            try requireCompatibleRecovery(existing, packageURL: packageURL, key: key)
            return OpenResult(
                home: home(key),
                recoveredUnsaved: true,
                generation: try claim(key: key)
            )
        }
        let materialized = try materialize(key: key, packageURL: packageURL)
        UnsavedFormatChoice.clear(key: key)
        return OpenResult(
            home: materialized,
            recoveredUnsaved: false,
            generation: try claim(key: key)
        )
    }

    static func recoverableDirtyHome(for packageURL: URL) throws -> URL? {
        guard let key = ProjectIdentity.existingKey(for: packageURL) else { return nil }
        let existing = home(key), fm = FileManager.default
        guard isComplete(existing, fm: fm), fm.fileExists(atPath: existing.appendingPathComponent(dirtyMarker).path) else { return nil }
        try WorkingCopyCommit.finishInterrupted(in: existing)
        try requireCompatibleRecovery(existing, packageURL: packageURL, key: key)
        return existing
    }

    /// Reads only. A project saved by a newer app is refused before anything in it is decoded or written.
    static func requireSupportedVersion(_ project: URL) throws {
        if case .bound(let binding) = ProjectPluginSettings.productionContractResolution(projectURL: project),
           binding.id == HostProductionContractBinding.current.id,
           let saved = SemanticVersion(binding.version),
           let supported = SemanticVersion(HostProductionContractBinding.current.version), saved > supported {
            throw PersistError.newerProject
        }
        if ProjectFileFormat.required.contains(where: { ProjectFileFormat.isNewer($0, at: project.appendingPathComponent($0)) }) {
            throw PersistError.newerProject
        }
        guard let dataRoot = DataRootResolver.dataRoot(of: project) else { return }
        if SchemaVersions.anyAhead(SchemaVersions.checkProjectVersions(dataRoot: dataRoot)) || SchemaVersions.planIsAhead(dataRoot: dataRoot) {
            throw PersistError.newerProject
        }
        if let pinned = savedKnowledgeRevision(dataRoot: dataRoot),
           !ProductionKnowledgeRevisionV1.allCases.contains(where: { SemanticVersion($0.rawValue) == pinned }) {
            throw PersistError.newerProject
        }
    }

    /// Read as plain text: a revision this app doesn't bundle can't be decoded, and a missing or damaged pin doesn't block opening.
    private static func savedKnowledgeRevision(dataRoot: URL) -> SemanticVersion? {
        struct SavedPin: Decodable { let revision: String }
        guard let data = try? Data(contentsOf: dataRoot.appendingPathComponent(ProductionKnowledgePinV1.filename)),
              let pin = try? JSONDecoder().decode(SavedPin.self, from: data) else { return nil }
        return SemanticVersion(pin.revision)
    }

    static func holdsNewerFiles(_ project: URL) -> Bool {
        do { try requireSupportedVersion(project) } catch PersistError.newerProject { return true } catch {}
        return false
    }

    /// A newer app may have written into the open working copy since it was opened.
    static func requireSavable(key: String) throws {
        if holdsNewerFiles(home(key)) { throw PersistError.newerProjectFiles }
    }

    private static func requireCompatibleRecovery(_ existing: URL, packageURL: URL, key: String) throws {
        try requireSupportedVersion(existing)
        try ProjectPluginSettings.validateProductionContractForOpen(projectURL: packageURL)
        try ProjectPluginSettings.validateProductionContractForOpen(projectURL: existing)
        let matchingPack = ProjectPluginSettings.bindingResolution(projectURL: packageURL)
            == ProjectPluginSettings.bindingResolution(projectURL: existing)
            || ProjectPackMigration.authorizesRecoveredUpgrade(projectURL: packageURL, recoveryURL: existing, workingCopyKey: key)
        let matchingProduction = ProjectPluginSettings.productionContractResolution(projectURL: packageURL)
            == ProjectPluginSettings.productionContractResolution(projectURL: existing)
        guard (matchingPack && matchingProduction)
                || holdsUnsavedProductionStart(existing, packageURL: packageURL, key: key) else {
            throw PersistError.recoveredFormatMismatch
        }
    }

    /// The unsaved Recovery copy whose format pack the user chose after the last save. Reads only, so the pack may
    /// still have to be installed or loaded before the copy opens.
    static func recoveryWithChosenPack(for packageURL: URL) -> URL? {
        guard let key = ProjectIdentity.existingKey(for: packageURL) else { return nil }
        let existing = home(key), fm = FileManager.default
        guard isComplete(existing, fm: fm), fm.fileExists(atPath: existing.appendingPathComponent(dirtyMarker).path),
              UnsavedFormatChoice.recovered(from: existing, packageURL: packageURL, key: key) != nil else { return nil }
        return existing
    }

    /// A format choice or production start made after the last save exists only in the Recovery copy. The saved project
    /// may still name another format pack. The copy is marked as changed before anything is declared, so an interrupted
    /// start may leave neither contract nor pipeline.
    static func holdsUnsavedProductionStart(_ existing: URL, packageURL: URL, key: String) -> Bool {
        let declared = ProjectPluginSettings.productionContractResolution(projectURL: existing)
        guard ProjectIdentity.existingKey(for: packageURL) == key, ProjectIdentity.existingKey(for: existing) == key,
              ProjectPluginSettings.productionContractResolution(projectURL: packageURL) == .absent,
              DataRootResolver.dataRoot(of: packageURL) == nil else { return false }
        let pack: ProjectPackBinding?
        switch ProjectPluginSettings.bindingResolution(projectURL: existing) {
        case .absent:
            guard declared == .absent || declared == .bound(.current) else { return false }
            pack = nil
        case .bound:
            guard declared == .absent,
                  let chosen = UnsavedFormatChoice.recovered(from: existing, packageURL: packageURL, key: key) else { return false }
            pack = chosen
        case .unreadable: return false
        }
        do {
            // The pipeline appears last; a crash before that leaves at most an empty folder or earlier exports.
            guard let dataRoot = DataRootResolver.dataRoot(of: existing) else { return try ExportDataRoot.holdsNoProduction(existing) }
            guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: pack,
                expectedProductionContract: pack == nil ? .current : nil) else { return false }
            _ = try YAMLArtifactStore(dataRoot: dataRoot).load(ProjectMeta.self, at: PipelineLayout.projectFile)
            try PhaseContractRuntime.requireInitializedWorkflowState(dataRoot: dataRoot, workflow: workflow)
            return try ProductionKnowledgePinStoreV1.load(dataRoot: dataRoot) != nil
        } catch { return false }
    }

    @discardableResult
    static func rematerialize(key: String, packageURL: URL?) throws -> URL {
        let generation = currentGeneration(key: key)
        let result = try materialize(key: key, packageURL: packageURL)
        if let generation {
            try writeClaim(generation, key: key)
        }
        return result
    }

    struct PreparedMaterialization: Sendable {
        fileprivate let key: String
        fileprivate let expectedGeneration: UUID
        fileprivate let staging: URL
        fileprivate let generation: UUID
        fileprivate let state: PreparedPipelineState

        func commit(validateCurrent: () throws -> Void) throws -> OpenResult {
            try state.lock.withLock {
                guard state.available else { throw PersistError.transactionFinished }
                return try generationLock.withLock {
                    try validateCurrent()
                    guard currentGeneration(key: key) == expectedGeneration else { throw PersistError.workingCopyChanged }
                    let destination = home(key)
                    guard renameatx_np(AT_FDCWD, destination.path, AT_FDCWD, staging.path, UInt32(RENAME_SWAP)) == 0 else {
                        throw POSIXError(.init(rawValue: errno) ?? .EIO)
                    }
                    state.available = false
                    UnsavedFormatChoice.clear(key: key)
                    BpyMediaReadScope.register(root: destination.appendingPathComponent(pipelineDir), generation: generation)
                    return OpenResult(home: destination, recoveredUnsaved: false, generation: generation)
                }
            }
        }

        func discard() {
            state.lock.withLock {
                state.available = false
                try? FileManager.default.removeItem(at: staging)
            }
        }
    }

    static func prepareRematerialization(key: String, packageURL: URL, expectedGeneration: UUID,
        validate: (URL) throws -> Void) throws -> PreparedMaterialization {
        try Task.checkCancellation()
        guard generationLock.withLock({ currentGeneration(key: key) == expectedGeneration }) else {
            throw PersistError.workingCopyChanged
        }
        let staging = try stageMaterialization(key: key, packageURL: packageURL)
        do {
            try BpyMediaReadScope.withTransaction(source: home(key).appendingPathComponent(pipelineDir),
                staging: staging.appendingPathComponent(pipelineDir)) { try validate(staging) }
            try Task.checkCancellation()
            let generation = UUID()
            try Data(generation.uuidString.utf8).write(to: staging.appendingPathComponent(generationMarker), options: .atomic)
            return PreparedMaterialization(key: key, expectedGeneration: expectedGeneration, staging: staging,
                generation: generation, state: PreparedPipelineState())
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    @discardableResult
    static func materialize(key: String, packageURL: URL?) throws -> URL {
        let fm = FileManager.default
        let staging = try stageMaterialization(key: key, packageURL: packageURL)
        do {
            let destination = home(key)
            try installWorkingCopy(staging, at: destination, key: key, fm: fm)
            return destination
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    private static func stageMaterialization(key: String, packageURL: URL?) throws -> URL {
        let fm = FileManager.default
        let recovery = AppPaths.ensure(AppPaths.recovery)
        let staging = recovery.appendingPathComponent(
            ".materialize-\(key)-\(UUID().uuidString)", isDirectory: true)
        do {
            guard let packageURL else {
                throw PersistError.incompletePackage(package: "Unsaved project")
            }
            try validatePackage(packageURL, fm: fm)
            try fm.copyItem(at: packageURL, to: staging)
            try requireSupportedVersion(staging)
            try Data().write(
                to: staging.appendingPathComponent(completeSentinel),
                options: .atomic
            )
            return staging
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    static func checkpoint(key: String, snapshot: Checkpoint) throws {
        let fm = FileManager.default
        let root = home(key)
        guard isComplete(root, fm: fm) else {
            throw PersistError.noWorkingCopy(key: key)
        }
        var change = WorkingCopyCommit.Change(files: [
            (Project.timelineFilename, snapshot.timeline),
            (Project.manifestFilename, snapshot.manifest),
            (Project.generationLogFilename, snapshot.generationLog),
        ])
        if let thumbnail = snapshot.thumbnail { change.files.append((Project.thumbnailFilename, thumbnail)) }
        if let editorState = snapshot.editorState { change.files.append((ProjectEditorState.filename, editorState)) }
        if let preferences = snapshot.modelPreferences {
            change.files.append((ProjectModelPreferences.filename, try preferences.encoded()))
            if let replaced = preferences.replaced { change.replaceable.append(replaced) }
        }
        try commit(key: key, change: change)
        // Separate, so a chat that can't be written never costs the edit.
        let chats = WorkingCopyCommit.Change(folders: [(ChatSessionStore.dirName, { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            for file in snapshot.chatSessionFiles {
                try file.data.write(to: directory.appendingPathComponent(file.name))
            }
        })])
        try WorkingCopyCommit.perform(chats, in: root)
    }

    /// Writes the named files and folders of the open working copy together, or none of them.
    static func commit(key: String, change: WorkingCopyCommit.Change) throws {
        guard isComplete(home(key), fm: .default) else { throw PersistError.noWorkingCopy(key: key) }
        // `WorkingCopyCommit` decides; checked first so a refused write doesn't mark the copy as changed.
        if change.files.contains(where: { ProjectFileFormat.required.contains($0.name)
            && ProjectFileFormat.isNewer($0.name, at: home(key).appendingPathComponent($0.name)) }) { throw PersistError.newerProjectFiles }
        try markDirty(key: key)
        try WorkingCopyCommit.perform(change, in: home(key))
    }

    static func markDirty(key: String) throws {
        let fm = FileManager.default
        let root = home(key)
        guard isComplete(root, fm: fm) else {
            throw PersistError.noWorkingCopy(key: key)
        }
        try Data().write(to: root.appendingPathComponent(dirtyMarker), options: .atomic)
    }

    /// Refuses to replace a working copy that changed while the new one was prepared.
    static func transact(
        key: String,
        markDirty: Bool = true,
        mutate: (URL) throws -> Void
    ) throws {
        let fm = FileManager.default
        let current = home(key)
        guard isComplete(current, fm: fm) else {
            throw PersistError.noWorkingCopy(key: key)
        }
        try WorkingCopyCommit.finishInterrupted(in: current)
        let staging = AppPaths.ensure(AppPaths.recovery).appendingPathComponent(
            ".transaction-\(key)-\(UUID().uuidString)",
            isDirectory: true
        )
        // While the copies are swapped, staging holds the only current state.
        var stagingIsDisposable = true
        do {
            let source = try copySettled(from: current, to: staging)
            try mutate(staging)
            if markDirty {
                try Data().write(
                    to: staging.appendingPathComponent(dirtyMarker),
                    options: .atomic
                )
            }
            try validatePackage(staging, fm: fm)
            try generationLock.withLock {
                try WorkingCopyCommit.exclusively {
                    guard try ProjectPackageRevision.capture(at: current).entries == source else { throw PersistError.changedDuringUpdate }
                    try swap(current, staging)
                    stagingIsDisposable = false
                    // Checked again on the outgoing copy, which nothing reaches by its path any more.
                    if (try? ProjectPackageRevision.capture(at: staging).entries) != source {
                        try swap(current, staging)
                        stagingIsDisposable = true
                        throw PersistError.changedDuringUpdate
                    }
                    stagingIsDisposable = true
                }
            }
            try? fm.removeItem(at: staging)
        } catch {
            if stagingIsDisposable { try? fm.removeItem(at: staging) }
            throw error
        }
    }

    private static func swap(_ first: URL, _ second: URL) throws {
        guard renameatx_np(AT_FDCWD, first.path, AT_FDCWD, second.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
    }

    /// Copies a working copy and returns the revision the copy stands for; refuses one written to meanwhile.
    private static func copySettled(from source: URL, to destination: URL) throws -> [ProjectPackageRevision.Entry] {
        let fm = FileManager.default
        let before = try ProjectPackageRevision.capture(at: source).entries
        try fm.copyItem(at: source, to: destination)
        let after = try ProjectPackageRevision.capture(at: source).entries
        guard before.count == after.count else { throw PersistError.changedDuringUpdate }
        for (old, new) in zip(before, after) where old != new {
            // Copying may touch a file's status date, so a file that differs only there is compared by content.
            guard old.path == new.path, old.kind == new.kind, old.size == new.size, old.modificationDate == new.modificationDate,
                  old.symbolicLinkDestination == new.symbolicLinkDestination,
                  new.kind != .file || fm.contentsEqual(
                    atPath: source.appendingPathComponent(new.path).path, andPath: destination.appendingPathComponent(new.path).path)
            else { throw PersistError.changedDuringUpdate }
        }
        return after
    }

    @discardableResult
    static func transactChange(
        key: String,
        markDirty: Bool = true,
        validateCurrent: (URL) throws -> Void = { _ in },
        mutate: (URL) throws -> Bool
    ) throws -> Bool {
        let fm = FileManager.default
        let current = home(key)
        guard isComplete(current, fm: fm) else {
            throw PersistError.noWorkingCopy(key: key)
        }
        try WorkingCopyCommit.finishInterrupted(in: current)
        let staging = AppPaths.ensure(AppPaths.recovery).appendingPathComponent(
            ".transaction-\(key)-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fm.copyItem(at: current, to: staging)
            let changed = try mutate(staging)
            guard changed else {
                try fm.removeItem(at: staging)
                return false
            }
            if markDirty {
                try Data().write(
                    to: staging.appendingPathComponent(dirtyMarker),
                    options: .atomic
                )
            }
            try validatePackage(staging, fm: fm)
            try validateCurrent(current)
            try installWorkingCopy(staging, at: current, key: key, fm: fm)
            return true
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    static func transactProject<Output>(
        at projectRoot: URL,
        markDirty: Bool = false,
        validateCurrent: (URL) throws -> Void = { _ in },
        mutate: (URL) throws -> Output
    ) throws -> Output {
        let fm = FileManager.default
        let root = projectRoot.standardizedFileURL
        let values = try root.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw PersistError.incompletePackage(package: root.lastPathComponent)
        }
        let staging = root.deletingLastPathComponent().appendingPathComponent(
            ".transaction-\(root.lastPathComponent)-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try WorkingCopyCommit.finishInterrupted(in: root)
            try fm.copyItem(at: root, to: staging)
            let result = try mutate(staging)
            if markDirty {
                try Data().write(
                    to: staging.appendingPathComponent(dirtyMarker),
                    options: .atomic
                )
                try validatePackage(staging, fm: fm)
            }
            try validateCurrent(root)
            _ = try fm.replaceItemAt(root, withItemAt: staging)
            return result
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    static func transactPipeline<Output>(
        at dataRoot: URL,
        validateCurrent: (URL) throws -> Void = { _ in },
        mutate: (URL) throws -> Output
    ) throws -> Output {
        let fm = FileManager.default
        let root = dataRoot.standardizedFileURL
        let values = try root.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        guard values.isDirectory == true,
              values.isSymbolicLink != true,
              root.lastPathComponent == pipelineDir else {
            throw PersistError.incompletePackage(package: root.lastPathComponent)
        }
        let projectHome = root.deletingLastPathComponent()
        let stagingHome = projectHome.deletingLastPathComponent().appendingPathComponent(
            ".pipeline-transaction-\(projectHome.lastPathComponent)-\(UUID().uuidString)",
            isDirectory: true
        )
        let stagingRoot = stagingHome.appendingPathComponent(
            pipelineDir,
            isDirectory: true
        )
        do {
            try WorkingCopyCommit.finishInterrupted(in: projectHome)
            try cloneProjectReadView(
                from: projectHome,
                to: stagingHome,
                fm: fm
            )
            let result = try mutate(stagingRoot)
            try validateCurrent(projectHome)
            _ = try fm.replaceItemAt(root, withItemAt: stagingRoot)
            try? fm.removeItem(at: stagingHome)
            return result
        } catch {
            try? fm.removeItem(at: stagingHome)
            throw error
        }
    }

    fileprivate final class PreparedPipelineState: @unchecked Sendable {
        let lock = NSLock()
        var available = true
    }

    struct PreparedPipelineTransaction<Output: Sendable>: Sendable {
        fileprivate let projectHome: URL
        fileprivate let root: URL
        fileprivate let stagingHome: URL
        fileprivate let stagingRoot: URL
        fileprivate let state: PreparedPipelineState
        let output: Output

        func commit(validateCurrent: (URL) throws -> Void) throws -> Output {
            try state.lock.withLock {
                guard state.available else { throw PersistError.transactionFinished }
                try WorkingCopyCommit.finishInterrupted(in: projectHome)
                try validateCurrent(projectHome)
                guard renameatx_np(AT_FDCWD, root.path, AT_FDCWD, stagingRoot.path, UInt32(RENAME_SWAP)) == 0 else {
                    throw POSIXError(.init(rawValue: errno) ?? .EIO)
                }
                state.available = false
                return output
            }
        }

        func discard() {
            state.lock.withLock {
                state.available = false
                try? FileManager.default.removeItem(at: stagingHome)
            }
        }
    }

    static func preparePipelineTransaction<Output: Sendable>(
        at dataRoot: URL, mutate: (URL) throws -> Output
    ) throws -> PreparedPipelineTransaction<Output> {
        let fm = FileManager.default
        let root = dataRoot.standardizedFileURL
        let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true,
              root.lastPathComponent == pipelineDir else {
            throw PersistError.incompletePackage(package: root.lastPathComponent)
        }
        let home = root.deletingLastPathComponent()
        let stagingHome = home.deletingLastPathComponent().appendingPathComponent(
            ".pipeline-transaction-\(home.lastPathComponent)-\(UUID().uuidString)", isDirectory: true)
        let stagingRoot = stagingHome.appendingPathComponent(pipelineDir, isDirectory: true)
        do {
            try WorkingCopyCommit.finishInterrupted(in: home)
            try cloneProjectReadView(from: home, to: stagingHome, fm: fm)
            try Task.checkCancellation()
            let output = try BpyMediaReadScope.withTransaction(source: root, staging: stagingRoot) { try mutate(stagingRoot) }
            return .init(projectHome: home, root: root, stagingHome: stagingHome,
                         stagingRoot: stagingRoot, state: PreparedPipelineState(), output: output)
        } catch {
            try? fm.removeItem(at: stagingHome)
            throw error
        }
    }

    private static func cloneProjectReadView(
        from source: URL,
        to destination: URL,
        fm: FileManager
    ) throws {
        guard try source.resourceValues(
            forKeys: [.volumeSupportsFileCloningKey]
        ).volumeSupportsFileCloning == true else {
            throw PersistError.readViewCloneUnavailable(
                package: source.lastPathComponent,
                detail: "The project volume doesn't support copy-on-write file clones."
            )
        }
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]
        var enumerationError: Error?
        guard let enumerator = fm.enumerator(
            at: source,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw PersistError.readViewCloneUnavailable(
                package: source.lastPathComponent,
                detail: "The project files couldn't be enumerated."
            )
        }
        let canonicalSource = source.resolvingSymlinksInPath().standardizedFileURL
        let canonicalDestination = destination.resolvingSymlinksInPath()
            .standardizedFileURL
        let sourceDescriptor = Darwin.open(
            canonicalSource.path,
            O_RDONLY | O_DIRECTORY | O_CLOEXEC
        )
        guard sourceDescriptor >= 0 else {
            throw PersistError.readViewCloneUnavailable(
                package: source.lastPathComponent,
                detail: "The project directory couldn't be opened for cloning: "
                    + String(cString: strerror(errno))
            )
        }
        defer { _ = Darwin.close(sourceDescriptor) }
        let destinationDescriptor = Darwin.open(
            canonicalDestination.path,
            O_RDONLY | O_DIRECTORY | O_CLOEXEC
        )
        guard destinationDescriptor >= 0 else {
            throw PersistError.readViewCloneUnavailable(
                package: source.lastPathComponent,
                detail: "The staging directory couldn't be opened for cloning: "
                    + String(cString: strerror(errno))
            )
        }
        defer { _ = Darwin.close(destinationDescriptor) }
        let prefix = canonicalSource.path.hasSuffix("/")
            ? canonicalSource.path
            : canonicalSource.path + "/"
        for case let item as URL in enumerator {
            let values = try item.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true {
                let relativePath = item.lastPathComponent
                throw PersistError.symbolicLink(path: relativePath)
            }
            let canonicalItem = item.resolvingSymlinksInPath().standardizedFileURL
            guard canonicalItem.path.hasPrefix(prefix) else {
                throw PersistError.readViewCloneUnavailable(
                    package: source.lastPathComponent,
                    detail: "A project path escaped the read-view clone."
                )
            }
            let relativePath = String(canonicalItem.path.dropFirst(prefix.count))
            let target = canonicalDestination.appendingPathComponent(relativePath)
            if values.isDirectory == true {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            guard values.isRegularFile == true else {
                throw PersistError.readViewCloneUnavailable(
                    package: source.lastPathComponent,
                    detail: "The project contains an unsupported file at \(relativePath)."
                )
            }
            try fm.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let status = relativePath.withCString { sourcePath in
                relativePath.withCString { targetPath in
                    clonefileat(
                        sourceDescriptor,
                        sourcePath,
                        destinationDescriptor,
                        targetPath,
                        UInt32(CLONE_NOFOLLOW_ANY)
                    )
                }
            }
            guard status == 0 else {
                let detail = String(cString: strerror(errno))
                throw PersistError.readViewCloneUnavailable(
                    package: source.lastPathComponent,
                    detail: "Copy-on-write cloning failed at \(relativePath): \(detail)"
                )
            }
        }
        if let enumerationError {
            throw PersistError.readViewCloneUnavailable(
                package: source.lastPathComponent,
                detail: "The project files couldn't be enumerated: "
                    + enumerationError.localizedDescription
            )
        }
    }

    static func holdsUnsavedWork(key: String) -> Bool {
        let fm = FileManager.default
        return isComplete(home(key), fm: fm) && fm.fileExists(atPath: home(key).appendingPathComponent(dirtyMarker).path)
    }

    /// The session closed and its unsaved changes were declined. Its files are removed once running work has stopped.
    static func declineUnsavedWork(key: String, ifGeneration generation: UUID) {
        generationLock.withLock {
            guard currentGeneration(key: key) == generation else { return }
            try? FileManager.default.removeItem(at: home(key).appendingPathComponent(dirtyMarker))
        }
    }

    static func markSaved(key: String) {
        try? FileManager.default.removeItem(at: home(key).appendingPathComponent(dirtyMarker))
        UnsavedFormatChoice.clear(key: key)
    }

    static func persist(
        key: String,
        to packageURL: URL,
        mintNewIdentity: Bool = false,
        validateSourceBeforeCommit: (URL) throws -> Void = { _ in }
    ) throws {
        let fm = FileManager.default
        let source = home(key)
        guard isComplete(source, fm: fm) else {
            throw PersistError.noWorkingCopy(key: key)
        }
        try WorkingCopyCommit.finishInterrupted(in: source)
        let parent = packageURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(
            ".\(packageURL.lastPathComponent).save-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fm.copyItem(at: source, to: staging)
            // The copy is what gets saved, so nothing written meanwhile is missed.
            if holdsNewerFiles(staging) { throw PersistError.newerProjectFiles }
            try sanitizePackageStaging(staging, fm: fm)
            if mintNewIdentity {
                let oldKey = ProjectIdentity.existingKey(for: staging)
                try ProjectIdentity.regenerate(at: staging)
                guard let newKey = ProjectIdentity.existingKey(for: staging),
                      newKey != oldKey else {
                    throw PersistError.identityNotRegenerated
                }
            }
            try commitStagedPackage(
                staging,
                to: packageURL,
                fm: fm,
                validateBeforeCommit: {
                    try validateSourceBeforeCommit(source)
                    // A newer app saved this project meanwhile; replacing another project is the user's choice in Save As.
                    if !mintNewIdentity, holdsNewerFiles(packageURL) { throw PersistError.newerProjectFiles }
                }
            )
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    enum PersistError: LocalizedError {
        case transactionFinished
        case workingCopyChanged
        case changedDuringUpdate
        case noWorkingCopy(key: String)
        case incompletePackage(package: String)
        case identityNotRegenerated
        case recoveredFormatMismatch
        case readViewCloneUnavailable(package: String, detail: String)
        case symbolicLink(path: String)
        case newerProject
        case newerProjectFiles
        case changedWhileSetAside
        case unsavedWorkInTrash(name: String)

        var errorDescription: String? {
            switch self {
            case .transactionFinished:
                return "This prepared change has already been applied or discarded. Prepare it again before applying."
            case .workingCopyChanged:
                return "The open project changed while preparing recovery. Reopen the project before discarding unsaved work."
            case .changedDuringUpdate:
                return "The project changed while its upgrade was prepared, so the upgrade was not applied. "
                    + "Your latest changes are kept. Try again."
            case .noWorkingCopy(let key):
                return "Couldn't save the project: no complete working copy for \(key). "
                    + "Your work is still on disk — quit without saving and report this."
            case .incompletePackage(let package):
                return "Couldn't save \(package) because the project copy is incomplete. "
                    + "The last saved package was left untouched."
            case .identityNotRegenerated:
                return "Couldn't create an independent identity for the project copy. "
                    + "The original project was left untouched."
            case .recoveredFormatMismatch:
                return "Couldn't recover unsaved work because its production workflow or format pack "
                    + "doesn't match the saved project. The saved project and recovery copy were left untouched."
            case .readViewCloneUnavailable(let package, let detail):
                return "Couldn't prepare \(package) for the pipeline phase. \(detail) "
                    + "No project files were changed."
            case .symbolicLink(let path):
                return "The project contains a symbolic link at \(path). "
                    + "NexGenVideo projects must be self-contained."
            case .newerProject:
                return "This project can't be opened in this version of NexGenVideo."
            case .newerProjectFiles:
                return "The project can't be saved in this version of NexGenVideo. The last save is unchanged."
            case .changedWhileSetAside:
                return "The project changed while its unsaved work was moved to the Trash. Your latest changes are kept. Try again."
            case .unsavedWorkInTrash:
                return "The unsaved work couldn't be recovered and is now in the Trash."
            }
        }

        var message: String {
            [errorDescription, recoverySuggestion].compactMap { $0 }.joined(separator: " ")
        }

        var recoverySuggestion: String? {
            switch self {
            case .newerProject:
                return "It was saved by a newer version. Update NexGenVideo, then open the project again."
            case .newerProjectFiles:
                return "A newer version changed its files. Update NexGenVideo, then open the project again."
            case .unsavedWorkInTrash(let name):
                return "Its last change was interrupted and is damaged. It is kept as “\(name)”. "
                    + "Open the project again to continue from the last save."
            default: return nil
            }
        }
    }

    static func discard(key: String) {
        generationLock.lock()
        defer { generationLock.unlock() }
        BpyMediaReadScope.close(root: home(key).appendingPathComponent(pipelineDir))
        try? FileManager.default.removeItem(at: home(key))
        UnsavedFormatChoice.clear(key: key)
    }

    /// Moves unsaved work the project can no longer continue on to the Trash as a project of its own, then retires the
    /// Recovery copy. The copy stays until the Trash holds it, and stays for good when it changed meanwhile.
    /// Returns whether what is in the Trash can be opened as a project.
    @discardableResult
    static func setAside(
        key: String, named name: String, keepsUnfinishedChange: Bool = false, trash: (URL) throws -> Void
    ) throws -> Bool {
        let fm = FileManager.default
        let source = home(key)
        guard isComplete(source, fm: fm) else { throw PersistError.noWorkingCopy(key: key) }
        if !keepsUnfinishedChange { try WorkingCopyCommit.finishInterrupted(in: source) }
        let recovery = AppPaths.ensure(AppPaths.recovery)
        let directory = recovery.appendingPathComponent(".aside-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let copy = directory.appendingPathComponent(name, isDirectory: true).appendingPathExtension(Project.fileExtension)
        let revision = try copySettled(from: source, to: copy)
        if keepsUnfinishedChange {
            // Under a visible name, or the cleanup below removes it.
            for (index, change) in [WorkingCopyCommit.name, WorkingCopyCommit.revertName].enumerated() {
                let unfinished = copy.appendingPathComponent(change)
                guard fm.fileExists(atPath: unfinished.path) else { continue }
                try fm.moveItem(at: unfinished, to: copy.appendingPathComponent("Unfinished Change" + (index == 0 ? "" : " 2")))
            }
        }
        try sanitizePackageStaging(copy, fm: fm)
        // Damaged format settings have no identity to replace and are kept as they are.
        if ProjectIdentity.existingKey(for: copy) != nil { try ProjectIdentity.regenerate(at: copy) }
        try validatePackage(copy, fm: fm)
        let opens = (try? ProjectPluginSettings.validateProductionContractForOpen(projectURL: copy)) != nil
        try trash(copy)
        try generationLock.withLock {
            try WorkingCopyCommit.exclusively {
                // Out of every writer's reach first, then checked, so nothing newer than the Trash copy is removed.
                let retired = recovery.appendingPathComponent(".retired-\(UUID().uuidString)", isDirectory: true)
                try fm.moveItem(at: source, to: retired)
                guard (try? ProjectPackageRevision.capture(at: retired).entries) == revision else {
                    try fm.moveItem(at: retired, to: source)
                    throw PersistError.changedWhileSetAside
                }
                BpyMediaReadScope.close(root: source.appendingPathComponent(pipelineDir))
                try? fm.removeItem(at: retired)
                UnsavedFormatChoice.clear(key: key)
            }
        }
        return opens
    }

    /// Save As continues in a new working copy; the songs undo can bring back follow it there.
    static func moveSongUndoFiles(from oldKey: String, to newKey: String) {
        let fm = FileManager.default
        let source = home(oldKey).appendingPathComponent(Project.mediaDirectoryName, isDirectory: true)
        let destination = home(newKey).appendingPathComponent(Project.mediaDirectoryName, isDirectory: true)
        for item in (try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? []
        where item.lastPathComponent.hasPrefix(songUndoPrefix) {
            do {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                try fm.moveItem(at: item, to: destination.appendingPathComponent(item.lastPathComponent))
            } catch {
                Log.project.error("couldn't keep a replaced song for undo: \(error.localizedDescription)")
            }
        }
    }

    static let songUndoPrefix = ".song-undo-"

    @discardableResult
    static func discard(key: String, ifGeneration generation: UUID) -> Bool {
        generationLock.lock()
        defer { generationLock.unlock() }
        guard currentGeneration(key: key) == generation else { return false }
        BpyMediaReadScope.close(root: home(key).appendingPathComponent(pipelineDir), generation: generation)
        do {
            try FileManager.default.removeItem(at: home(key))
            UnsavedFormatChoice.clear(key: key)
            return true
        } catch {
            return false
        }
    }

    private static func claim(key: String) throws -> UUID {
        let generation = UUID()
        try writeClaim(generation, key: key)
        return generation
    }

    private static func writeClaim(_ generation: UUID, key: String) throws {
        generationLock.lock()
        defer { generationLock.unlock() }
        try Data(generation.uuidString.utf8).write(
            to: home(key).appendingPathComponent(generationMarker),
            options: .atomic
        )
        BpyMediaReadScope.register(root: home(key).appendingPathComponent(pipelineDir), generation: generation)
    }

    private static func currentGeneration(key: String) -> UUID? {
        let url = home(key).appendingPathComponent(generationMarker)
        guard let data = try? Data(contentsOf: url),
              let raw = String(data: data, encoding: .utf8)
        else { return nil }
        return UUID(uuidString: raw)
    }

    private static let idleKeys: Set<URLResourceKey> = [.contentAccessDateKey, .contentModificationDateKey]

    /// Time since a store entry was last touched — the later of last access and last modification, so a
    /// project merely reopened (read, not written) still counts as recently used. Unknown dates → fresh.
    private static func idle(_ url: URL, now: Date) -> TimeInterval {
        let v = try? url.resourceValues(forKeys: idleKeys)
        let last = max(v?.contentAccessDate ?? .distantPast, v?.contentModificationDate ?? .distantPast)
        return last == .distantPast ? 0 : now.timeIntervalSince(last)
    }

    /// Retire idle working copies from the Recovery store so it can't grow without bound. A clean close
    /// already discards a project's copy; only a crash leaves one behind. "Idle" means untouched — no
    /// read OR write — past `graceInterval`. A project that's open or recent (its key in `liveKeys`) is
    /// always spared; the age gate is the real safety. Deliberately never inspects a source path, so a
    /// file the user merely MOVED is never mistaken for deleted. Runs off the main thread at launch.
    static func sweepIdleProjectData(liveKeys: Set<String>, graceInterval: TimeInterval = 14 * 24 * 3600) {
        purgeKeyedStore(AppPaths.recovery, liveKeys: liveKeys, graceInterval: graceInterval)
        // Quarantined salvage (unsentineled copies set aside during materialize) is scratch — age it out.
        purgeAged(AppPaths.recovery.appendingPathComponent(".quarantine", isDirectory: true),
                  graceInterval: graceInterval)
        // The Caches tier (generation staging, decode/proxy scratch) is expendable and the OS may purge
        // it anyway — retire idle project-keyed entries on the same schedule as the working copies.
        purgeKeyedStore(AppPaths.projectCachesRoot, liveKeys: liveKeys, graceInterval: graceInterval)
    }

    /// Purge idle `p-…` entries from a project-keyed store, sparing anything in `liveKeys`. Testable in
    /// isolation via a temp `store`.
    static func purgeKeyedStore(_ store: URL, liveKeys: Set<String>, graceInterval: TimeInterval) {
        let fm = FileManager.default
        let now = Date()
        guard let items = try? fm.contentsOfDirectory(
            at: store, includingPropertiesForKeys: Array(idleKeys), options: [.skipsHiddenFiles]) else { return }
        for item in items {
            let key = item.lastPathComponent
            guard key.hasPrefix("p-") else { continue }          // a project store entry, not a stray
            if liveKeys.contains(key) { continue }               // open or recent — its data is live
            if idle(item, now: now) > graceInterval {
                try? fm.removeItem(at: item)
                Log.project.notice("swept idle project data \(key) in \(store.lastPathComponent)")
            }
        }
    }

    private static func purgeAged(_ dir: URL, graceInterval: TimeInterval) {
        let fm = FileManager.default
        let now = Date()
        guard let items = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(idleKeys), options: []) else { return }
        for item in items where idle(item, now: now) > graceInterval { try? fm.removeItem(at: item) }
    }

    private static func isComplete(_ root: URL, fm: FileManager) -> Bool {
        fm.fileExists(atPath: root.appendingPathComponent(completeSentinel).path)
            && fm.fileExists(atPath: root.appendingPathComponent(Project.timelineFilename).path)
    }

    private static func validatePackage(_ package: URL, fm: FileManager) throws {
        var isDirectory = ObjCBool(false)
        guard fm.fileExists(atPath: package.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              fm.fileExists(
                atPath: package.appendingPathComponent(Project.timelineFilename).path
        ) else {
            throw PersistError.incompletePackage(package: package.lastPathComponent)
        }
        try validateNoSymbolicLinks(in: package, fm: fm)
    }

    static func validateForOpen(_ package: URL) throws {
        try validatePackage(package, fm: .default)
    }

    private static func validateNoSymbolicLinks(
        in root: URL,
        fm: FileManager
    ) throws {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey]
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: []
        ) else {
            throw PersistError.incompletePackage(package: root.lastPathComponent)
        }
        for case let item as URL in enumerator {
            if try item.resourceValues(forKeys: Set(keys)).isSymbolicLink == true {
                throw PersistError.symbolicLink(
                    path: item.path.replacingOccurrences(
                        of: root.path + "/",
                        with: ""
                    )
                )
            }
        }
    }

    private static func installWorkingCopy(
        _ staging: URL,
        at destination: URL,
        key: String,
        fm: FileManager
    ) throws {
        generationLock.lock()
        defer { generationLock.unlock() }
        guard fm.fileExists(atPath: destination.path) else {
            try fm.moveItem(at: staging, to: destination)
            return
        }
        if !isComplete(destination, fm: fm) {
            let quarantineRoot = AppPaths.ensure(
                AppPaths.recovery.appendingPathComponent(".quarantine", isDirectory: true)
            )
            let quarantine = quarantineRoot.appendingPathComponent(
                "\(key)-\(UUID().uuidString)",
                isDirectory: true
            )
            try fm.moveItem(at: destination, to: quarantine)
            do {
                try fm.moveItem(at: staging, to: destination)
                Log.project.notice(
                    "quarantined an incomplete working copy to \(quarantine.lastPathComponent)"
                )
            } catch {
                try? fm.moveItem(at: quarantine, to: destination)
                throw error
            }
            return
        }
        _ = try fm.replaceItemAt(destination, withItemAt: staging)
    }

    private static func replaceDirectory(
        at destination: URL,
        with staging: URL,
        fm: FileManager
    ) throws {
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
    }

    static func sanitizePackageStaging(
        _ root: URL,
        fm: FileManager = .default
    ) throws {
        try validateNoSymbolicLinks(in: root, fm: fm)
        let topLevel = try fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        )
        for item in topLevel {
            let name = item.lastPathComponent
            guard internalNames.contains(name) || name.hasPrefix(".chat-") || WorkingCopyCommit.isInternal(name) else { continue }
            try fm.removeItem(at: item)
        }
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            throw PersistError.incompletePackage(package: root.lastPathComponent)
        }
        var partials: [URL] = []
        while let item = enumerator.nextObject() as? URL {
            let name = item.lastPathComponent
            let isKnownPartial = name.hasSuffix(".partial")
                && (name.hasPrefix(".import-") || name.hasPrefix(".song-"))
            guard isKnownPartial else { continue }
            partials.append(item)
            if try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                enumerator.skipDescendants()
            }
        }
        for item in partials.sorted(by: { $0.path.count > $1.path.count }) {
            try fm.removeItem(at: item)
        }
    }

    static func commitStagedPackage(
        _ staging: URL,
        to destination: URL,
        fm: FileManager = .default,
        validateBeforeCommit: () throws -> Void = {}
    ) throws {
        try validatePackage(staging, fm: fm)
        try validateBeforeCommit()
        try replaceDirectory(at: destination, with: staging, fm: fm)
        try validatePackage(destination, fm: fm)
    }
}
