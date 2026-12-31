import AppKit
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

private struct ProjectEditableContents: Sendable {
    var timeline: Timeline
    var manifest: MediaManifest?
    var generationLog: GenerationLog?
    var thumbnail: Data?
    var effectResourceProblems: [ProjectEffectResources.Problem]
    var modelPreferences: ProjectModelPreferences
}

private struct ProjectPackageContents: Sendable {
    var timeline: Timeline
    var manifest: MediaManifest?
    var generationLog: GenerationLog?
    var thumbnail: Data?
    var workingCopyKey: String
    var workingCopy: ProjectWorkingCopy.OpenResult
    var effectResourceProblems: [ProjectEffectResources.Problem]
    var modelPreferences: ProjectModelPreferences
}

private struct ProjectPackageSnapshot: Sendable {
    var timeline: Data
    var manifest: Data?
    var generationLog: Data?
    var thumbnail: Data?
    var chatSessionFiles: [(name: String, data: Data)]
    var workingCopyKey: String?
    var mintNewIdentity: Bool
    var packDeclaration: ProjectPackGate.MutationDeclaration
    var packVerificationRoot: URL
    var editorState: Data
    var modelPreferences: ProjectModelPreferences
}

final class VideoProject: NSDocument {

    static let typeIdentifier = Project.typeIdentifier

    let editorViewModel: EditorViewModel

    override init() {
        editorViewModel = EditorViewModel()
        super.init()
    }

    init(agentService: AgentService) {
        editorViewModel = EditorViewModel(agentService: agentService)
        super.init()
    }

    /// Decoded off-main in read(), applied during editor-session initialization.
    private nonisolated(unsafe) var loadedTimeline: Timeline?
    private nonisolated(unsafe) var loadedManifest: MediaManifest?
    private nonisolated(unsafe) var loadedGenerationLog: GenerationLog?
    private nonisolated(unsafe) var loadedThumbnail: Data?
    private nonisolated(unsafe) var loadedEffectResourceProblems: [ProjectEffectResources.Problem] = []
    private nonisolated(unsafe) var loadedWorkingCopyKey: String?
    private nonisolated(unsafe) var loadedWorkingCopy: ProjectWorkingCopy.OpenResult?
    private nonisolated(unsafe) var loadedModelPreferences: ProjectModelPreferences?

    /// Captured on main thread before writes may continue off-main.
    private nonisolated(unsafe) var snapshotTimeline: Data?
    private nonisolated(unsafe) var snapshotManifest: Data?
    private nonisolated(unsafe) var snapshotGenerationLog: Data?
    private nonisolated(unsafe) var snapshotThumbnail: Data?
    private nonisolated(unsafe) var snapshotChatSessionFiles: [(name: String, data: Data)] = []
    private nonisolated(unsafe) var snapshotSourceProjectURL: URL?
    private nonisolated(unsafe) var snapshotWorkingCopyKey: String?
    private nonisolated(unsafe) var snapshotMintNewIdentity = false
    private nonisolated(unsafe) var snapshotPackDeclaration: ProjectPackGate.MutationDeclaration?
    private nonisolated(unsafe) var snapshotPackVerificationRoot: URL?
    private nonisolated(unsafe) var snapshotPreparedForWrite = false
    private nonisolated(unsafe) var snapshotCaptureError: Error?
    private var checkpointFailurePresented = false
    private var knownPackageRevision: ProjectPackageRevision?

    // MARK: - Persistence

    // Only ⌘S / the close+quit review writes the package (working-copy model, docs/PROJECT_STORAGE.md) —
    // `true` silently rewrote it during editing AND suppressed the standard unsaved-changes prompt.
    override class var autosavesInPlace: Bool { false }

    @MainActor
    static func load(from url: URL, agentService: AgentService? = nil,
                     configureEditor: (@MainActor (EditorViewModel) -> Void)? = nil) async throws -> VideoProject {
        var contents = try await Task.detached(priority: .userInitiated) {
            try readProjectPackage(at: url)
        }.value
        let doc = agentService.map { VideoProject(agentService: $0) } ?? VideoProject()
        configureEditor?(doc.editorViewModel)
        doc.fileURL = url
        doc.fileType = typeIdentifier
        doc.applyLoadedContents(contents)
        if try doc.applyPendingPackUpgrade() {
            contents = try await Task.detached(priority: .userInitiated) {
                try readProjectPackage(at: url)
            }.value
            contents.workingCopy = .init(
                home: contents.workingCopy.home,
                recoveredUnsaved: false,
                generation: contents.workingCopy.generation
            )
            doc.applyLoadedContents(contents)
            doc.updateChangeCount(.changeDone)
        }
        try doc.recordKnownPackageState(at: url)
        return doc
    }

    override func read(from url: URL, ofType typeName: String) throws {
        applyLoadedContents(try Self.readProjectPackage(at: url))
    }

    private nonisolated func applyLoadedContents(_ contents: ProjectPackageContents) {
        loadedTimeline = contents.timeline
        loadedManifest = contents.manifest
        loadedGenerationLog = contents.generationLog
        loadedThumbnail = contents.thumbnail
        loadedEffectResourceProblems = contents.effectResourceProblems
        loadedWorkingCopyKey = contents.workingCopyKey
        loadedWorkingCopy = contents.workingCopy
        loadedModelPreferences = contents.modelPreferences
        Log.project.notice(
            "read ok tracks=\(self.loadedTimeline?.tracks.count ?? 0)",
            telemetry: "Project read",
            data: [
                "tracks": loadedTimeline?.tracks.count ?? 0,
                "clips": loadedTimeline?.tracks.reduce(0) { $0 + $1.clips.count } ?? 0,
                "media": loadedManifest?.entries.count ?? 0,
                "hasGenerationLog": loadedGenerationLog != nil
            ]
        )
    }

    @MainActor
    private func applyPendingPackUpgrade() throws -> Bool {
        guard let projectURL = fileURL,
              let key = loadedWorkingCopyKey else { return false }
        return try ProjectPackMigration.applyPending(
            projectURL: projectURL,
            workingCopyKey: key
        )
    }

    private nonisolated static func readProjectPackage(at url: URL) throws -> ProjectPackageContents {
        try ProjectWorkingCopy.requireSupportedVersion(url)
        try ProjectPluginSettings.validateProductionContractForOpen(projectURL: url)
        if ProjectIdentity.existingKey(for: url) == nil {
            try ProjectWorkingCopy.validateForOpen(url)
            _ = try readEditableContents(at: url, normalizeResources: false)
        }
        let key = try ProjectIdentity.key(for: url)
        let workingCopy = try ProjectWorkingCopy.open(key: key, packageURL: url)
        let contents = try readEditableContents(at: workingCopy.home)

        return ProjectPackageContents(
            timeline: contents.timeline,
            manifest: contents.manifest,
            generationLog: contents.generationLog,
            thumbnail: contents.thumbnail,
            workingCopyKey: key,
            workingCopy: workingCopy,
            effectResourceProblems: contents.effectResourceProblems,
            modelPreferences: contents.modelPreferences
        )
    }

    private nonisolated static func readEditableContents(
        at root: URL,
        normalizeResources: Bool = true
    ) throws -> ProjectEditableContents {
        try ProjectPluginSettings.validateProductionContractForOpen(projectURL: root)
        let data = try requiredData(Project.timelineFilename, in: root)
        let timeline: Timeline
        do {
            timeline = try JSONDecoder().decode(Timeline.self, from: data)
        } catch {
            Log.project.error("read: timeline decode failed: \(String(describing: error))")
            throw error
        }

        let resources = try ProjectEffectResources.open(timeline: timeline, projectRoot: root, importLegacy: normalizeResources)
        let manifest: MediaManifest?
        if let manifestData = try optionalData(Project.manifestFilename, in: root) {
            do {
                manifest = try JSONDecoder().decode(MediaManifest.self, from: manifestData)
            } catch let error as ProjectWorkingCopy.PersistError {
                throw error
            } catch {
                Log.project.error("read manifest decode failed bytes=\(manifestData.count) error=\(error)")
                throw CocoaError(.fileReadCorruptFile)
            }
        } else {
            manifest = nil
        }

        let generationLog: GenerationLog?
        if let logData = try optionalData(Project.generationLogFilename, in: root) {
            do {
                generationLog = try JSONDecoder().decode(
                    GenerationLog.self,
                    from: logData
                )
            } catch {
                Log.project.error(
                    "read generation log decode failed bytes=\(logData.count) error=\(error)"
                )
                throw CocoaError(.fileReadCorruptFile)
            }
        } else {
            generationLog = nil
        }
        _ = try ChatSessionStore.loadThrowing(from: root)
        let thumbnail = try optionalData(Project.thumbnailFilename, in: root)
        let modelPreferences = try ProjectModelPreferences.read(in: root)

        return ProjectEditableContents(
            timeline: ProjectEditorState.restoring(ProjectEditorState.read(in: root), to: resources.timeline),
            manifest: manifest,
            generationLog: generationLog,
            thumbnail: thumbnail,
            effectResourceProblems: resources.problems,
            modelPreferences: modelPreferences
        )
    }

    nonisolated static func validateEditableContents(at root: URL) throws {
        _ = try readEditableContents(at: root)
    }

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, completionHandler: @escaping (Error?) -> Void) {
        // Backstop against any direct write path that bypasses the shared project-open gate.
        if let contextError = Self.saveContextError(
            isMainThread: Thread.isMainThread
        ) {
            Log.project.error("save refused: off-main save entry")
            completionHandler(contextError)
            return
        }
        if let blocked = MainActor.assumeIsolated({ packUnavailable(savingTo: url) }) {
            completionHandler(blocked)
            return
        }
        captureSaveSnapshot(verificationRoot: editorViewModel.workingRoot ?? fileURL ?? url)
        if let captureError = snapshotCaptureError {
            clearSaveSnapshot()
            completionHandler(captureError)
            return
        }
        snapshotSourceProjectURL = fileURL
        snapshotMintNewIdentity = saveOperation == .saveAsOperation || saveOperation == .saveToOperation
        let savedWorkingCopyKey = snapshotWorkingCopyKey
        let migrationSourceURL = fileURL
        let clearsWorkingCopy = saveOperation != .saveToOperation
        if saveOperation == .saveOperation, Self.sameFile(fileURL, url) {
            refreshKnownPackageStateIfContentsUnchanged(at: url)
        }
        super.save(to: url, ofType: typeName, for: saveOperation) { error in
            if error == nil, clearsWorkingCopy {
                if let savedWorkingCopyKey {
                    ProjectWorkingCopy.markSaved(key: savedWorkingCopyKey)
                    if let migrationSourceURL {
                        ProjectPackMigration.complete(
                            projectURL: migrationSourceURL
                        )
                    }
                    ProjectPackMigration.complete(projectURL: url)
                }
                do {
                    try self.recordKnownPackageState(at: url)
                } catch {
                    Log.project.error(
                        "saved package state refresh failed: \(error.localizedDescription)"
                    )
                }
            } else if error != nil {
                self.clearSaveSnapshot()
            }
            completionHandler(error)
        }
    }

    func recordKnownPackageState(at url: URL) throws {
        let revision = try ProjectPackageRevision.capture(at: url)
        knownPackageRevision = revision
        fileModificationDate = revision.packageModificationDate
    }

    @discardableResult
    func refreshKnownPackageStateIfContentsUnchanged(at url: URL) -> Bool {
        guard let knownPackageRevision else { return false }
        do {
            let currentDate = try FileManager.default.attributesOfItem(atPath: url.path)[
                .modificationDate
            ] as? Date
            guard currentDate != fileModificationDate else { return false }
            let current = try ProjectPackageRevision.capture(at: url)
            guard current.entries == knownPackageRevision.entries else {
                let changes = knownPackageRevision.changedPaths(comparedTo: current)
                Log.project.notice(
                    "save found changed package content: \(changes.prefix(8).joined(separator: ", "))"
                )
                return false
            }
            self.knownPackageRevision = current
            fileModificationDate = current.packageModificationDate
            Log.project.notice("save accepted package timestamp drift after content verification")
            return true
        } catch {
            Log.project.notice(
                "save couldn't verify package timestamp drift: \(error.localizedDescription)"
            )
            return false
        }
    }

    private nonisolated static func sameFile(_ lhs: URL?, _ rhs: URL) -> Bool {
        guard let lhs else { return false }
        return lhs.standardizedFileURL.resolvingSymlinksInPath()
            == rhs.standardizedFileURL.resolvingSymlinksInPath()
    }

    nonisolated static func saveContextError(
        isMainThread: Bool
    ) -> ProjectSaveContextError? {
        isMainThread ? nil : ProjectSaveContextError()
    }

    /// The project's format pack must be ACTIVE before its package may be rewritten. Anything other
    /// than `.satisfied` — not installed, refused by the load gate, or an update awaiting relaunch —
    /// means the session is running on the generic phase set, and persisting that shape would quietly
    /// reshape the project.
    @MainActor
    private func packUnavailable(savingTo url: URL) -> Error? {
        let verificationRoot = editorViewModel.workingRoot ?? fileURL ?? url
        switch ProjectPackGate.evaluate(
            projectURL: verificationRoot,
            declaredPack: editorViewModel.declaredPluginName
        ) {
        case .satisfied:
            do {
                _ = try ProjectPackGate.requireLiveMutation(
                    projectURL: verificationRoot,
                    declaredPack: editorViewModel.declaredPluginName,
                    declaredBinding: editorViewModel.declaredPluginBinding,
                    declaredProductionContract: editorViewModel.declaredProductionContract
                )
                return nil
            } catch {
                return ProjectFormatSettingsUnavailableError(
                    problem: "do not match the format pack trusted by this session"
                )
            }
        case .unreadable:
            return ProjectFormatSettingsUnavailableError()
        case .settingsMissing:
            return ProjectFormatSettingsUnavailableError(
                problem: "are missing"
            )
        case .inconsistent(let expected, let resolved):
            return ProjectFormatSettingsUnavailableError(
                problem: "conflict: this session declares “\(expected)” "
                    + "but the live project resolves “\(resolved)”"
            )
        case .missing(let id), .missingVersion(let id, _):
            return PackUnavailableError(packID: id, detail: nil)
        case .needsRestart(let binding):
            return PackUnavailableError(packID: binding.id, detail: nil)
        case .incompatible(let id, let reason):
            return PackUnavailableError(packID: id, detail: reason)
        }
    }

    override func write(to url: URL, ofType typeName: String) throws {
        if !snapshotPreparedForWrite {
            guard Thread.isMainThread else {
                Log.project.error("save: snapshot not prepared for off-main write()")
                throw CocoaError(.fileWriteUnknown)
            }
            if let blocked = MainActor.assumeIsolated({
                packUnavailable(savingTo: url)
            }) {
                throw blocked
            }
            MainActor.assumeIsolated {
                captureSaveSnapshot(
                    verificationRoot: editorViewModel.workingRoot ?? fileURL ?? url
                )
                snapshotSourceProjectURL = fileURL
            }
        }
        if let captureError = snapshotCaptureError {
            clearSaveSnapshot()
            throw captureError
        }
        defer {
            clearSaveSnapshot()
        }
        guard let data = snapshotTimeline,
              let packDeclaration = snapshotPackDeclaration,
              let packVerificationRoot = snapshotPackVerificationRoot,
              let editorState = snapshotEditorState,
              let modelPreferences = snapshotModelPreferences else {
            Log.project.error("save: prepared snapshot is incomplete at write()")
            throw CocoaError(.fileWriteUnknown)
        }

        try Self.writeProjectPackage(
            ProjectPackageSnapshot(
                timeline: data,
                manifest: snapshotManifest,
                generationLog: snapshotGenerationLog,
                thumbnail: snapshotThumbnail,
                chatSessionFiles: snapshotChatSessionFiles,
                workingCopyKey: snapshotWorkingCopyKey,
                mintNewIdentity: snapshotMintNewIdentity,
                packDeclaration: packDeclaration,
                packVerificationRoot: packVerificationRoot,
                editorState: editorState,
                modelPreferences: modelPreferences
            ),
            to: url,
            sourceURL: snapshotSourceProjectURL
        )
    }

    private func captureSaveSnapshot(verificationRoot: URL) {
        clearSaveSnapshot()
        snapshotPackDeclaration = ProjectPackGate.MutationDeclaration(
            packName: editorViewModel.declaredPluginName,
            binding: editorViewModel.declaredPluginBinding,
            productionContract: editorViewModel.declaredProductionContract
        )
        snapshotPackVerificationRoot = verificationRoot
        do {
            try requireEditableWorkingCopy()
            snapshotTimeline = try JSONEncoder().encode(editorViewModel.timeline)
            snapshotEditorState = try ProjectEditorState.capture(editorViewModel.timeline)
            editorViewModel.adoptNewerModelPreferences()
            snapshotModelPreferences = editorViewModel.projectModelPreferences
            snapshotManifest = try JSONEncoder().encode(editorViewModel.mediaManifest)
            snapshotGenerationLog = try JSONEncoder().encode(editorViewModel.generationLog)
            var chatFiles: [(name: String, data: Data)] = []
            for session in editorViewModel.agentService.sessions where session.hasPersistedContent {
                guard let data = ChatSessionStore.encodeSession(session) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                chatFiles.append((name: "\(session.id.uuidString).json", data: data))
            }
            snapshotChatSessionFiles = chatFiles
            snapshotThumbnail = captureThumbnail()
            snapshotCaptureError = nil
        } catch {
            snapshotCaptureError = error
        }
        snapshotWorkingCopyKey = editorViewModel.openWorkingCopyKey
        if snapshotWorkingCopyKey == nil, editorViewModel.projectURL != nil {
            snapshotCaptureError = ProjectWorkingCopy.PersistError.noWorkingCopy(
                key: editorViewModel.workingCopyKey ?? "unknown"
            )
        }
        snapshotPreparedForWrite = true
    }

    private nonisolated func clearSaveSnapshot() {
        snapshotTimeline = nil
        snapshotEditorState = nil
        snapshotModelPreferences = nil
        snapshotManifest = nil
        snapshotGenerationLog = nil
        snapshotThumbnail = nil
        snapshotChatSessionFiles = []
        snapshotSourceProjectURL = nil
        snapshotWorkingCopyKey = nil
        snapshotMintNewIdentity = false
        snapshotPackDeclaration = nil
        snapshotPackVerificationRoot = nil
        snapshotCaptureError = nil
        snapshotPreparedForWrite = false
    }

    private func checkpointWorkingCopy() {
        do {
            guard editorViewModel.openWorkingCopyKey != nil else { return }
            try checkpointForProductionUpgrade()
            checkpointFailurePresented = false
        } catch {
            Log.project.error("working-copy checkpoint failed: \(error.localizedDescription)")
            if let reason = editorViewModel.workingCopyWriteBlockReason { editorViewModel.mediaPanelToast = MediaPanelToast(message: reason) } else if !checkpointFailurePresented {
                checkpointFailurePresented = true
                presentError(error)
            }
        }
    }

    func checkpointForProductionUpgrade() throws {
        draftCheckpointTask?.cancel()
        draftCheckpointTask = nil
        try requireEditableWorkingCopy()
        guard let key = editorViewModel.openWorkingCopyKey else { throw CocoaError(.fileWriteUnknown) }
        editorViewModel.adoptNewerModelPreferences()
        var chatFiles: [(name: String, data: Data)] = []
        for session in editorViewModel.agentService.sessions where session.hasPersistedContent {
            guard let data = ChatSessionStore.encodeSession(session) else { throw CocoaError(.fileWriteUnknown) }
            chatFiles.append((name: "\(session.id.uuidString).json", data: data))
        }
        let snapshot = ProjectWorkingCopy.Checkpoint(
            timeline: try JSONEncoder().encode(editorViewModel.timeline),
            manifest: try JSONEncoder().encode(editorViewModel.mediaManifest),
            generationLog: try JSONEncoder().encode(editorViewModel.generationLog),
            thumbnail: cachedThumbnail,
            chatSessionFiles: chatFiles,
            editorState: try ProjectEditorState.capture(editorViewModel.timeline),
            modelPreferences: editorViewModel.projectModelPreferences
        )
        try ProjectWorkingCopy.checkpoint(key: key, snapshot: snapshot)
    }

    private func requireEditableWorkingCopy() throws {
        if let reason = editorViewModel.workingCopyWriteBlockReason {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                userInfo: [NSLocalizedDescriptionKey: reason])
        }
    }

    private nonisolated static func requiredData(_ name: String, in packageURL: URL) throws -> Data {
        do {
            return try Data(contentsOf: packageURL.appendingPathComponent(name, isDirectory: false), options: [.mappedIfSafe])
        } catch {
            Log.project.error("read: missing \(name) in package")
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private nonisolated static func optionalData(_ name: String, in packageURL: URL) throws -> Data? {
        let url = packageURL.appendingPathComponent(name, isDirectory: false)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url, options: [.mappedIfSafe])
    }

    private nonisolated static func writeProjectPackage(_ snapshot: ProjectPackageSnapshot, to packageURL: URL, sourceURL: URL?) throws {
        let validateBinding = {
            _ = try ProjectPackGate.requireMutation(
                projectURL: snapshot.packVerificationRoot,
                declaredPack: snapshot.packDeclaration.packName,
                declaredBinding: snapshot.packDeclaration.binding,
                declaredProductionContract: snapshot.packDeclaration.productionContract
            )
        }
        try validateBinding()
        let liveTimeline = try JSONDecoder().decode(Timeline.self, from: snapshot.timeline)
        let portableTimeline = try ProjectEffectResources.portable(liveTimeline, projectRoot: snapshot.packVerificationRoot)
        let portableData = try JSONEncoder().encode(portableTimeline)
        if let key = snapshot.workingCopyKey {
            // Before the checkpoint, so a refused save changes nothing.
            try ProjectWorkingCopy.requireSavable(key: key)
            try ProjectWorkingCopy.checkpoint(
                key: key,
                snapshot: ProjectWorkingCopy.Checkpoint(
                    timeline: portableData,
                    manifest: snapshot.manifest,
                    generationLog: snapshot.generationLog,
                    thumbnail: snapshot.thumbnail,
                    chatSessionFiles: snapshot.chatSessionFiles,
                    editorState: snapshot.editorState,
                    modelPreferences: snapshot.modelPreferences
                )
            )
            try ProjectWorkingCopy.persist(
                key: key,
                to: packageURL,
                mintNewIdentity: snapshot.mintNewIdentity,
                validateSourceBeforeCommit: { _ in
                    try validateBinding()
                }
            )
            return
        }

        let fm = FileManager.default
        let parent = packageURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(
            ".\(packageURL.lastPathComponent).save-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: staging) }
        if let sourceURL, fm.fileExists(atPath: sourceURL.path) {
            try fm.copyItem(at: sourceURL, to: staging)
            try ProjectWorkingCopy.sanitizePackageStaging(staging, fm: fm)
        } else {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        }
        for resource in try ProjectEffectResources.capture(timeline: portableTimeline, projectRoot: snapshot.packVerificationRoot) {
            let destination = try ProjectEffectResources.url(for: resource.path, projectRoot: staging)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.copyItem(at: resource.url, to: destination) }
        }
        _ = try ProjectEffectResources.capture(timeline: portableTimeline, projectRoot: staging)
        try snapshot.editorState.write(to: staging.appendingPathComponent(ProjectEditorState.filename), options: .atomic)
        let preferencesURL = staging.appendingPathComponent(ProjectModelPreferences.filename)
        if let preferences = try snapshot.modelPreferences.encoded() {
            try preferences.write(to: preferencesURL, options: .atomic)
        } else if fm.fileExists(atPath: preferencesURL.path) {
            try fm.removeItem(at: preferencesURL)
        }
        try portableData.write(
            to: staging.appendingPathComponent(Project.timelineFilename),
            options: .atomic
        )
        if let manifest = snapshot.manifest {
            try manifest.write(
                to: staging.appendingPathComponent(Project.manifestFilename),
                options: .atomic
            )
        }
        if let log = snapshot.generationLog {
            try log.write(
                to: staging.appendingPathComponent(Project.generationLogFilename),
                options: .atomic
            )
        }
        if let thumbnail = snapshot.thumbnail {
            try thumbnail.write(
                to: staging.appendingPathComponent(Project.thumbnailFilename),
                options: .atomic
            )
        }
        try writeChatDirectory(snapshot.chatSessionFiles, to: staging, fm: fm)
        if snapshot.mintNewIdentity {
            let oldKey = ProjectIdentity.existingKey(for: staging)
            try ProjectIdentity.regenerate(at: staging)
            guard let newKey = ProjectIdentity.existingKey(for: staging),
                  newKey != oldKey else {
                throw ProjectWorkingCopy.PersistError.identityNotRegenerated
            }
        }
        try ProjectWorkingCopy.commitStagedPackage(
            staging,
            to: packageURL,
            fm: fm,
            validateBeforeCommit: validateBinding
        )
    }

    private nonisolated static func writeChatDirectory(_ files: [(name: String, data: Data)], to packageURL: URL, fm: FileManager) throws {
        let chatURL = packageURL.appendingPathComponent(ChatSessionStore.dirName, isDirectory: true)
        if fm.fileExists(atPath: chatURL.path) {
            try fm.removeItem(at: chatURL)
        }
        try fm.createDirectory(at: chatURL, withIntermediateDirectories: true)
        for file in files {
            try file.data.write(to: chatURL.appendingPathComponent(file.name, isDirectory: false), options: .atomic)
        }
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        editorViewModel.isDocumentEdited = isDocumentEdited
        if change == .changeDone || change == .changeUndone || change == .changeRedone {
            checkpointWorkingCopy()
        }
    }

    override func updateChangeCount(withToken changeCountToken: Any, for saveOperation: NSDocument.SaveOperationType) {
        super.updateChangeCount(withToken: changeCountToken, for: saveOperation)
        editorViewModel.isDocumentEdited = isDocumentEdited
    }

    override var displayName: String! {
        get { fileURL?.deletingPathExtension().lastPathComponent ?? Project.defaultProjectName }
        set { super.displayName = newValue }
    }

    override var fileURL: URL? {
        get { super.fileURL }
        set {
            let oldURL = super.fileURL
            super.fileURL = newValue
            if let oldURL, let newURL = newValue,
               oldURL.standardizedFileURL != newURL.standardizedFileURL {
                MainActor.assumeIsolated {
                    ProjectRegistry.shared.updateURL(from: oldURL, to: newURL)
                    // Save As retargets the whole project: re-point the editor at the new package so
                    // media destinations and the working-copy key follow it (fileURL changes AFTER
                    // write(), so the new package already holds the just-persisted pipeline), then
                    // retire the old location's working copy.
                    // Save-As leaves the old package in place (its id is still readable → discard the now-
                    // orphaned copy). A move/rename leaves nothing at oldURL, so existingKey is nil and we
                    // discard nothing — the live copy stays under the unchanged UUID key.
                    let oldKey = ProjectIdentity.existingKey(for: oldURL)
                    editorViewModel.projectURL = newURL
                    editorViewModel.agentService.loadSessions(
                        from: editorViewModel.workingCopyHome
                    )
                    if let oldKey,
                       let activeKey = editorViewModel.openWorkingCopyKey,
                       activeKey == editorViewModel.workingCopyKey,
                       oldKey != activeKey {
                        ProjectWorkingCopy.moveSongUndoFiles(from: oldKey, to: activeKey)
                        ProjectWorkingCopy.discard(key: oldKey)
                    }
                }
            }
        }
    }

    // MARK: - Close

    override func close() {
        BpyRuntimeHost.shared.unregister(document: self)
        draftCheckpointTask?.cancel()
        draftCheckpointTask = nil
        let generationRestoration = generationRestorationTask
        generationRestoration?.cancel()
        generationRestorationTask = nil
        // Clean close (any save/don't-save prompt already resolved) → drop the working copy so the next
        // launch doesn't mistake it for crash-surviving unsaved work.
        if let key = editorViewModel.openWorkingCopyKey, let generation = editorViewModel.openWorkingCopyGeneration {
            ProjectWorkingCopy.declineUnsavedWork(key: key, ifGeneration: generation)
        }
        // A recovered copy this session never opened still needs its upgrade request.
        if let fileURL, (try? ProjectWorkingCopy.recoverableDirtyHome(for: fileURL)) == nil {
            ProjectPackMigration.withdrawOnClose(projectURL: fileURL)
        }
        editorViewModel.generationBatchCoordinator.cancelForClose()
        editorViewModel.releaseWorkingCopy(afterGenerationRestoration: generationRestoration)
        super.close()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .projectDocumentSetChanged, object: self)
            AppState.shared.projectDidClose(self)
        }
    }

    // MARK: - Window setup

    nonisolated static let projectWindowFrameAutosaveName = "NexGenVideoWindow-v5"

    /// Screen-relative initial content size, capped and floored without exceeding the desktop.
    nonisolated static func defaultProjectContentSize(visible: NSRect) -> NSSize {
        let cap = AppTheme.Window.projectDefault
        let floor = AppTheme.Window.projectMin
        // The visible frame is a hard ceiling: on a desktop smaller than `projectMin`
        // the floor would otherwise push the window past the screen edge.
        let w = min(max(visible.width * AppTheme.Window.projectWidthFraction, floor.width), cap.width, visible.width)
        let h = min(max(visible.height * AppTheme.Window.projectHeightFraction, floor.height), cap.height, visible.height)
        return NSSize(width: w, height: h)
    }

    /// Shrink + nudge a window frame so it never exceeds or falls off the visible screen.
    nonisolated static func clampToScreen(_ frame: NSRect, visible: NSRect) -> NSRect {
        WindowGeometry.clampToScreen(frame, visible: visible)
    }

    enum SessionPresentation: Equatable, Sendable { case nativeWindow, editorSession }

    override func makeWindowControllers() {
        prepareEditorSession(presentation: .nativeWindow)
    }

    func prepareEditorSession(presentation: SessionPresentation) {
        cachedThumbnail = loadedThumbnail
        loadedThumbnail = nil
        editorViewModel.effectResourceProblems = loadedEffectResourceProblems
        loadedEffectResourceProblems = []
        if let loaded = loadedTimeline {
            editorViewModel.timeline = loaded
            loadedTimeline = nil
        }
        if let loaded = loadedModelPreferences {
            editorViewModel.projectModelPreferences = loaded
            loadedModelPreferences = nil
        }
        editorViewModel.applyDefaultWorkspaceFocus()
        editorViewModel.undoManager = undoManager
        if let loadedWorkingCopyKey, let loadedWorkingCopy, let fileURL {
            editorViewModel.adoptWorkingCopy(
                loadedWorkingCopy,
                key: loadedWorkingCopyKey,
                packageURL: fileURL
            )
            self.loadedWorkingCopyKey = nil
            self.loadedWorkingCopy = nil
        } else {
            editorViewModel.projectURL = fileURL
        }
        editorViewModel.agentService.loadSessions(from: editorViewModel.workingCopyHome)
        editorViewModel.onWorkingCopyReset = { [weak self] home in
            await self?.reloadEditableContents(from: home) ?? false
        }
        editorViewModel.agentService.onSessionsChanged = { [weak self] in
            self?.updateChangeCount(.changeDone)
        }
        editorViewModel.agentService.onDraftChanged = { [weak self] in
            self?.noteAgentDraftChange()
        }
        // A pipeline change lives only in the working copy until saved — mark the document edited so
        // ⌘S persists it into the package and the user is warned before closing without saving.
        editorViewModel.onPipelineChanged = { [weak self] in
            self?.updateChangeCount(.changeDone)
        }

        if presentation == .nativeWindow {
            let editorView = EditorWindowContentView()
                .environment(editorViewModel)
            let hostingController = NSHostingController(rootView: editorView.tint(AppTheme.Accent.primary))
            hostingController.sizingOptions = []
            // fullSizeContentView adds a titlebar-height safe-area inset; without dropping it the layout
            // slides down a full row (an empty strip above TitleBarView, panel headers hidden behind it).
            // TitleBarView must occupy the real titlebar row — traffic lights overlay its leading inset.
            hostingController.safeAreaRegions = []

            let window = EditorWindow(contentViewController: hostingController)
            // Custom chrome owns the titlebar row; install it before applying content-size geometry.
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            // v5 retires the previous saved default once; later user resizing remains preserved.
            let restored = window.setFrameUsingName(Self.projectWindowFrameAutosaveName)
            window.setFrameAutosaveName(Self.projectWindowFrameAutosaveName)
            // Compute the visible frame AFTER restore so a frame saved on a different or
            // since-changed display clamps against the screen it actually lands on, not the
            // window's initial screen.
            let visible = (window.screen ?? NSScreen.main)?.visibleFrame
                ?? NSRect(origin: .zero, size: AppTheme.Window.fallbackVisibleFrame)
            // Screen-aware minimum: never force the window larger than the desktop it opens on.
            window.minSize = NSSize(width: min(AppTheme.Window.projectMin.width, visible.width),
                                    height: min(AppTheme.Window.projectMin.height, visible.height))
            if restored {
                window.setFrame(
                    WindowGeometry.restoredFrame(window.frame, minimum: window.minSize, visible: visible),
                    display: false
                )
            } else {
                window.setContentSize(Self.defaultProjectContentSize(visible: visible))
                window.center()
            }
            window.appearance = NSAppearance(named: .darkAqua)
            // Background-drag also moved the window under clip drags; TitleBarView owns window dragging.
            window.isMovableByWindowBackground = false
            window.backgroundColor = NSColor(AppTheme.Background.surfaceColor)

            let controller = EditorWindowController(editorViewModel: editorViewModel, window: window)
            controller.onBecameKey = { [weak self] window in
                guard let self else { return }
                AppState.shared.projectWindowDidBecomeKey(self, window: window)
            }
            window.delegate = controller
            controller.shouldCascadeWindows = true
            controller.installKeyMonitor()
            addWindowController(controller)

            window.standardWindowButton(.documentIconButton)?.isHidden = true
        }

        if let manifest = loadedManifest {
            editorViewModel.mediaManifest = manifest
            loadedManifest = nil
            restoreAssetsFromManifest()
        }
        if let log = loadedGenerationLog {
            editorViewModel.generationLog = log
            loadedGenerationLog = nil
        } else {
            editorViewModel.seedGenerationLogFromAssets()
        }
        editorViewModel.searchIndex.projectOpened()
        if !editorViewModel.recoveredUnsavedWork {
            let batchRestoration = editorViewModel.generationBatchCoordinator.resume(editor: editorViewModel)
            let editor = editorViewModel
            generationRestorationTask = Task { [weak editor] in
                guard let editor else { return }
                await withTaskCancellationHandler {
                    await editor.generationService.reconcileOpenRuns(editor: editor)
                    await batchRestoration?.value
                } onCancel: { batchRestoration?.cancel() }
            }
        }
        editorViewModel.updateTelemetryContext()
        Telemetry.breadcrumb(
            "Project opened",
            category: "project",
            data: editorViewModel.telemetrySnapshot()
        )
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .projectDocumentSetChanged, object: self)
        }
    }

    func reloadEditableContents(from home: URL,
        beforeApply: (@MainActor @Sendable () async -> Void)? = nil) async -> Bool {
        guard editorViewModel.workingCopyHome == home,
              let key = editorViewModel.openWorkingCopyKey,
              let generation = editorViewModel.openWorkingCopyGeneration else { return false }
        draftCheckpointTask?.cancel()
        draftCheckpointTask = nil
        let result = await Task.detached(priority: .userInitiated) {
            Result { try Self.readEditableContents(at: home) }
        }.value
        await beforeApply?()
        guard !Task.isCancelled, editorViewModel.workingCopyHome == home,
              editorViewModel.openWorkingCopyKey == key,
              editorViewModel.openWorkingCopyGeneration == generation else { return false }
        switch result {
        case .success(let contents):
            editorViewModel.timeline = contents.timeline
            editorViewModel.effectResourceProblems = contents.effectResourceProblems
            editorViewModel.mediaManifest = contents.manifest ?? MediaManifest()
            editorViewModel.generationLog = contents.generationLog ?? GenerationLog()
            editorViewModel.projectModelPreferences = contents.modelPreferences
            cachedThumbnail = contents.thumbnail
            editorViewModel.agentService.loadSessions(from: home)
            editorViewModel.mediaAssets.removeAll()
            restoreAssetsFromManifest()
            return true
        case .failure(let error):
            Log.project.error(
                "discard recovery reload failed: \(error.localizedDescription)"
            )
            editorViewModel.mediaPanelToast = MediaPanelToast(message: "The saved project could not be reloaded: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Thumbnail

    private var cachedThumbnail: Data?
    private var thumbnailInFlight = false
    private nonisolated static let thumbnailMaxPixelSize = 640

    private func captureThumbnail() -> Data? {
        if let cached = cachedThumbnail { return cached }
        guard !thumbnailInFlight else { return nil }
        thumbnailInFlight = true
        Task { [weak self] in
            await self?.generateThumbnail()
        }
        return nil
    }

    /// Picks the first usable video-track clip and generates a jpeg
    private func generateThumbnail() async {
        defer { thumbnailInFlight = false }

        struct Candidate { let url: URL; let isVideo: Bool; let trimStartFrame: Int }
        var candidates: [Candidate] = []
        for track in editorViewModel.timeline.tracks where track.type == .video {
            for clip in track.clips {
                guard clip.mediaType == .image || clip.mediaType == .video,
                      let url = editorViewModel.mediaResolver.expectedURL(for: clip.mediaRef) else { continue }
                candidates.append(Candidate(
                    url: url,
                    isVideo: clip.mediaType == .video,
                    trimStartFrame: clip.trimStartFrame
                ))
            }
        }
        let fps = editorViewModel.timeline.fps
        guard !candidates.isEmpty else { return }

        let maxPixelSize = Self.thumbnailMaxPixelSize
        let data: Data? = await Task.detached(priority: .utility) {
            for candidate in candidates {
                if candidate.isVideo {
                    // Async `loadTracks` / `image(at:)` — no blocking semaphore wait.
                    let asset = AVURLAsset(url: candidate.url)
                    guard (try? await asset.loadTracks(withMediaType: .video).first) != nil else { continue }
                    let generator = AVAssetImageGenerator(asset: asset)
                    // Aspect-preserving box; frame is ~640px on the long edge.
                    generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
                    generator.appliesPreferredTrackTransform = true
                    let time = CMTime(value: CMTimeValue(candidate.trimStartFrame), timescale: CMTimeScale(max(fps, 1)))
                    guard let cgImage = try? await generator.image(at: time).image else { continue }
                    return NSBitmapImageRep(cgImage: cgImage).representation(using: .jpeg, properties: [.compressionFactor: 0.7])
                } else if let image = ImageEncoder.thumbnail(url: candidate.url, maxPixelSize: maxPixelSize),
                          let data = ImageEncoder.encodeJPEG(image, quality: 0.7) {
                    return data
                }
            }
            return nil
        }.value

        guard let data else { return }
        cachedThumbnail = data
        guard let workingCopyHome = editorViewModel.workingCopyHome else { return }
        let thumbURL = workingCopyHome.appendingPathComponent(
            Project.thumbnailFilename,
            isDirectory: false
        )
        try? await Task.detached(priority: .utility) {
            try data.write(to: thumbURL, options: .atomic)
        }.value
    }

    // MARK: - Media restore

    private func restoreAssetsFromManifest() {
        let cache = editorViewModel.mediaVisualCache
        let resolver = editorViewModel.mediaResolver
        var restored = 0
        var missing = 0
        var missingRefs: Set<String> = []
        for entry in editorViewModel.mediaManifest.entries {
            guard let url = resolver.expectedURL(for: entry.id) else {
                Log.project.warning("restore: could not resolve URL for entry id=\(entry.id) name=\(entry.name)")
                missing += 1
                missingRefs.insert(entry.id)
                continue
            }
            let asset = MediaAsset(entry: entry, resolvedURL: url)
            editorViewModel.mediaAssets.append(asset)
            guard FileManager.default.fileExists(atPath: url.path) else {
                Log.project.warning("restore: media file missing id=\(entry.id) name=\(entry.name) path=\(url.path)")
                missing += 1
                missingRefs.insert(entry.id)
                continue
            }
            restored += 1
            if asset.type == .audio || asset.type == .video {
                cache.generateWaveform(for: asset)
            }
            if asset.type == .video {
                cache.generateVideoThumbnails(for: asset)
            }
            if asset.type == .image {
                cache.generateImageThumbnail(for: asset)
            }
            Task { await asset.loadMetadata() }
        }
        editorViewModel.missingMediaRefs = missingRefs
        Log.project.notice(
            "restore ok restored=\(restored) missing=\(missing)",
            telemetry: "Media restored",
            data: ["restored": restored, "missing": missing, "manifestEntries": editorViewModel.mediaManifest.entries.count]
        )
    }

    private func noteAgentDraftChange() {
        super.updateChangeCount(.changeDone)
        editorViewModel.isDocumentEdited = isDocumentEdited
        draftCheckpointTask?.cancel()
        guard let key = editorViewModel.openWorkingCopyKey,
              let generation = editorViewModel.openWorkingCopyGeneration else {
            draftCheckpointTask = nil
            return
        }
        draftCheckpointTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, !Task.isCancelled, self.editorViewModel.openWorkingCopyKey == key,
                  self.editorViewModel.openWorkingCopyGeneration == generation else { return }
            self.draftCheckpointTask = nil
            self.checkpointWorkingCopy()
        }
    }

    private(set) var draftCheckpointTask: Task<Void, Never>?
    private nonisolated(unsafe) var snapshotEditorState: Data?
    private nonisolated(unsafe) var snapshotModelPreferences: ProjectModelPreferences?
    private(set) var generationRestorationTask: Task<Void, Never>?

}
