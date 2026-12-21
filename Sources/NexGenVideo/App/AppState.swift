import SwiftUI
import UniformTypeIdentifiers
import NexGenEngine

struct ProjectOpenOptions {
    var startTutorial = false
}

@Observable
@MainActor
final class AppState {
    static let shared = AppState()

    @ObservationIgnored
    private var backendObserver: NSObjectProtocol?

    private(set) var activeProject: VideoProject?

    private(set) var mcpService: MCPService?

    var hasVisibleKeyProjectWindow: Bool {
        NSDocumentController.shared.documents
            .compactMap { $0 as? VideoProject }
            .contains { project in
                project.windowControllers.contains {
                    $0.window?.isVisible == true && $0.window?.isKeyWindow == true
                }
            }
    }

    private init() {
        backendObserver = NotificationCenter.default.addObserver(
            forName: .agentBackendChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconcileMCPService()
            }
        }
    }

    isolated deinit {
        if let backendObserver {
            NotificationCenter.default.removeObserver(backendObserver)
        }
    }

    var isMCPRequiredByAgent: Bool {
        AgentBackendPreference.selected == .claudeCode
    }

    var isMCPEnabled: Bool {
        isMCPRequiredByAgent || MCPService.isEnabledPreference
    }

    func startMCPService() {
        guard mcpService == nil else { return }
        guard isMCPEnabled else {
            Log.mcp.notice("mcp disabled in settings; not starting")
            return
        }
        let service = MCPService(editorProvider: { [weak self] in
            self?.activeProject?.editorViewModel
        })
        service.start()
        mcpService = service
    }

    func stopMCPService() {
        guard let service = mcpService else { return }
        Task { @MainActor [weak self] in
            await service.stop()
            guard let self, self.mcpService === service else { return }
            self.mcpService = nil
            if self.isMCPEnabled {
                self.startMCPService()
            }
        }
    }

    func setMCPEnabled(_ enabled: Bool) {
        guard !isMCPRequiredByAgent else { return }
        MCPService.isEnabledPreference = enabled
        reconcileMCPService()
    }

    func setAgentBackend(_ backend: AgentBackend) {
        AgentBackendPreference.set(backend)
        reconcileMCPService()
    }

    func restartMCPService() {
        guard isMCPEnabled else {
            stopMCPService()
            return
        }
        if let mcpService {
            mcpService.restart()
        } else {
            startMCPService()
        }
    }

    func reconcileMCPService() {
        if isMCPEnabled {
            startMCPService()
        } else {
            stopMCPService()
        }
    }

    /// Return to Home. `persist: true` (a real "go to Home" while the document stays open) saves the
    /// project first, since autosave-in-place is off. `persist: false` is the post-close teardown, where
    /// the Save/Don't-Save review has ALREADY decided — re-saving there fails on the just-released
    /// working copy, and the failed-save alert would block app termination on "Don't Save".
    func showHome(persist: Bool = true) {
        guard let project = activeProject else {
            HomeWindowController.shared.showWindow(nil)
            return
        }
        let presentHome = {
            if let url = project.fileURL {
                ProjectRegistry.shared.register(url)
            }
            project.windowControllers.forEach { $0.window?.orderOut(nil) }
            if self.activeProject === project {
                self.activeProject = nil
            }
            HomeWindowController.shared.showWindow(nil)
        }
        if persist, project.isDocumentEdited, let url = project.fileURL {
            // On failure (e.g. the format pack is unavailable), surface it and stay in the editor rather
            // than hiding a project with unsaved work.
            project.save(to: url, ofType: VideoProject.typeIdentifier, for: .saveOperation) { error in
                DispatchQueue.main.async {
                    if let error {
                        NSAlert(error: error).runModal()
                    } else {
                        presentHome()
                    }
                }
            }
        } else {
            presentHome()
        }
    }

    func showEditor(for project: VideoProject) {
        activeProject = project
        project.showWindows()
        hideHomeIfProjectWindowIsKey(for: project)
    }

    func projectWindowDidBecomeKey(_ project: VideoProject, window: NSWindow) {
        guard window.isVisible,
              project.windowControllers.contains(where: { $0.window === window }) else {
            return
        }
        activeProject = project
        HomeWindowController.shared.window?.orderOut(nil)
    }

    private func hideHomeIfProjectWindowIsKey(for project: VideoProject) {
        guard project.windowControllers.contains(where: {
            $0.window?.isVisible == true && $0.window?.isKeyWindow == true
        }) else { return }
        HomeWindowController.shared.window?.orderOut(nil)
    }

    func projectDidClose(_ project: VideoProject) {
        guard activeProject === project else { return }
        activeProject = nil

        let remaining = NSDocumentController.shared.documents
            .compactMap { $0 as? VideoProject }
            .filter { $0 !== project && !$0.windowControllers.isEmpty }
        guard let next = remaining.first(where: {
            $0.windowControllers.contains { $0.window?.isVisible == true }
        }) ?? remaining.first else {
            HomeWindowController.shared.showWindow(nil)
            return
        }

        showEditor(for: next)
        next.windowControllers.first?.window?.makeKeyAndOrderFront(nil)
    }

    func upgradeActiveProjectPack() {
        guard let project = activeProject,
              let projectURL = project.fileURL,
              let workingRoot = project.editorViewModel.workingRoot else { return }
        guard productionUpgradeIsIdle(project) else { return }
        guard case .bound(let source) = ProjectPluginSettings.bindingResolution(
            projectURL: workingRoot
        ) else {
            notify(
                message: "Save the project before upgrading its format pack",
                informative: "The current pack version must be pinned in the project first."
            )
            return
        }
        if case .bound(let saved) = ProjectPluginSettings.bindingResolution(
            projectURL: projectURL
        ), saved == source {
            schedulePackUpgrade(
                projectURL: projectURL,
                source: source
            )
            return
        }
        project.save(
            to: projectURL,
            ofType: VideoProject.typeIdentifier,
            for: .saveOperation
        ) { error in
            DispatchQueue.main.async {
                if let error {
                    NSAlert(error: error).runModal()
                } else {
                    self.schedulePackUpgrade(
                        projectURL: projectURL,
                        source: source
                    )
                }
            }
        }
    }

    private func schedulePackUpgrade(
        projectURL: URL,
        source: ProjectPackBinding
    ) {
        guard let target = PluginUpdateCenter.shared.restartTarget(for: source.id),
              let installed = PluginLoader.usableInstalledInfo(for: target),
              target != source else {
            notify(
                message: "No format-pack upgrade is ready",
                informative: "Check Format Packs in Settings for updates."
            )
            return
        }
        guard ProjectPackMigration.upgradeKind(
                  source: source,
                  target: target
              ) == .bindingOnly
                || installed.info.migratesFrom.contains(source.projectSchema) else {
            notify(
                message: "This project can't be upgraded automatically",
                informative: "The installed pack doesn't declare a migration from "
                    + "\(source.projectSchema) to \(target.projectSchema)."
            )
            return
        }
        let lease: ProductionUpgradeLease?
        do { lease = try acquireProductionUpgradeLease(projectURL: projectURL) }
        catch { NSAlert(error: error).runModal(); return }
        defer { releaseProductionUpgradeLease(lease) }
        let reset: ProductionWorkflowRecoveryMigration.Intent?
        do { reset = try productionResetPreview(projectURL: projectURL, source: .pack(source), target: target) }
        catch is CancellationError { return }
        catch { NSAlert(error: error).runModal(); return }
        guard confirm(
            message: "Upgrade this project to \(source.id) \(target.version)",
            informative: "NexGenVideo will restart, upgrade a Recovery copy, and keep "
                + "the saved project untouched until you save." + (reset.map { "\n\n" + $0.explanation } ?? ""),
            action: "Upgrade and Restart"
        ) else { return }
        do {
            try requireProductionUpgradeLease(lease)
            let request = try ProjectPackMigration.prepareSchedule(
                projectURL: projectURL,
                source: source,
                target: target,
                productionReset: reset,
                sourceRoot: productionUpgradeSourceRoot(projectURL)
            )
            AppRelaunch.now {
                ProjectPackMigration.commitForRelaunch(request)
                AppRelaunchIntentStore.save(.openProject(projectURL))
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    func enrollActiveProjectInProduction(expectedEditor: EditorViewModel? = nil) {
        guard let project = activeProject,
              expectedEditor == nil || expectedEditor === project.editorViewModel else { return }
        Task { @MainActor in
            guard let projectURL = project.fileURL, let root = project.editorViewModel.workingRoot,
                  let key = project.editorViewModel.openWorkingCopyKey, productionUpgradeIsIdle(project) else { return }
            let editor = project.editorViewModel
            let phaseRoot = DataRootResolver.dataRoot(of: root) ?? root
            guard let lease = editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: phaseRoot,
                label: "Production workflow upgrade") else { return }
            var holdsLease = true
            defer { if holdsLease { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: phaseRoot, id: lease) } }
            do {
                try project.checkpointForProductionUpgrade()
                let intent = try ProductionWorkflowRecoveryMigration.preview(projectURL: projectURL, sourceRoot: root,
                                                                             source: .core, target: .core)
                guard let window = project.windowForSheet, window.isVisible else { return }
                let alert = confirmationAlert(message: "Start a new production workflow", informative: intent.explanation,
                                              action: "Start Production")
                let response = await withCheckedContinuation { continuation in
                    alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
                }
                guard response == .alertFirstButtonReturn, window.isVisible,
                      project.windowControllers.contains(where: { $0.window === window }) else { return }
                guard editor.workingRoot == root, editor.openWorkingCopyKey == key,
                      project.fileURL == projectURL, productionUpgradeIsIdle(project, ownedMutation: lease, notifyUser: false),
                      editor.pipelinePhaseRunCoordinator.holdsMutation(projectRoot: phaseRoot, id: lease) else {
                    throw GateBlocked("The project changed while the production upgrade review was open. Review it again.")
                }
                try ProductionWorkflowRecoveryMigration.requireSourceCurrent(intent, root: root)
                try ProjectPackMigration.migrateCoreWorkingCopy(projectURL: projectURL, workingCopyKey: key, intent: intent)
                try editor.reloadProductionWorkflowDeclaration(ownedMutation: lease)
                editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: phaseRoot, id: lease)
                holdsLease = false
                await editor.refreshEngineState()
            } catch is CancellationError {
            } catch { NSAlert(error: error).runModal() }
        }
    }

    struct ProductionUpgradeBlocker: Equatable {
        let message: String
        let informative: String
    }

    /// An unsent composer draft or staged task never blocks; it is checkpointed with the Recovery copy.
    static func productionUpgradeAgentBlocker(_ editor: EditorViewModel) -> ProductionUpgradeBlocker? {
        let agent = editor.agentService
        if agent.isStreaming {
            return .init(message: "Wait for the agent to finish",
                         informative: "The production workflow can't change while the agent is working. Stop the agent or wait for its reply.")
        }
        guard let blocker = agent.composerBlocker
                ?? (editor.generationBatchCoordinator.pending == nil ? nil : AgentService.ComposerBlocker.generationBatch) else { return nil }
        switch blocker {
        case .dialog:
            return .init(message: "Answer the agent's question first",
                         informative: "The production workflow can't change while the agent waits for your answer.")
        case .repairPause:
            return .init(message: "Resolve the paused repair first",
                         informative: "The production workflow can't change while a planning repair is paused. Choose how to continue in the agent panel.")
        case .spendApproval:
            return .init(message: "Review the spending approval first",
                         informative: "The production workflow can't change while a paid generation waits for your approval.")
        case .generationBatch:
            return .init(message: "Review the generation batch first",
                         informative: "The production workflow can't change while a generation batch waits for your approval.")
        case .gateApproval:
            return .init(message: "Review the phase approval first",
                         informative: "The production workflow can't change while a phase approval is open.")
        case .hostFollowUp:
            return .init(message: "Wait for the agent to continue",
                         informative: "The agent is resuming after your decision. The production workflow can change once it finishes.")
        }
    }

    private func productionUpgradeIsIdle(_ project: VideoProject, ownedMutation: UUID? = nil, notifyUser: Bool = true) -> Bool {
        let editor = project.editorViewModel
        if let blocker = Self.productionUpgradeAgentBlocker(editor) {
            if notifyUser { notify(message: blocker.message, informative: blocker.informative) }
            return false
        }
        let root = editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) } ?? editor.workingRoot
        if let root, editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) != nil,
           ownedMutation.map({ editor.pipelinePhaseRunCoordinator.holdsMutation(projectRoot: root, id: $0) }) != true {
            if notifyUser { notify(message: "Finish the current production job first", informative: "The workflow cannot change while its phase is running.") }
            return false
        }
        if let key = editor.openWorkingCopyKey, ExportQueue.shared.jobs(ownerKey: key).contains(where: { !$0.status.isTerminal }) {
            if notifyUser { notify(message: "Finish the current export first", informative: "The workflow cannot change while delivery is running.") }
            return false
        }
        return true
    }

    private func productionUpgradeSourceRoot(_ projectURL: URL) throws -> URL {
        if let project = productionUpgradeProject(projectURL),
           let root = project.editorViewModel.workingRoot { return root }
        return try ProjectWorkingCopy.recoverableDirtyHome(for: projectURL) ?? projectURL
    }

    private func productionUpgradeProject(_ projectURL: URL) -> VideoProject? {
        let documents = NSDocumentController.shared.documents.compactMap { $0 as? VideoProject }
        return documents.first { $0.fileURL?.standardizedFileURL == projectURL.standardizedFileURL }
            ?? activeProject.flatMap { $0.fileURL?.standardizedFileURL == projectURL.standardizedFileURL ? $0 : nil }
    }

    private struct ProductionUpgradeLease {
        let project: VideoProject
        let editor: EditorViewModel
        let root: URL
        let id: UUID
    }

    private func acquireProductionUpgradeLease(projectURL: URL) throws -> ProductionUpgradeLease? {
        guard let project = productionUpgradeProject(projectURL), let home = project.editorViewModel.workingRoot else { return nil }
        guard productionUpgradeIsIdle(project, notifyUser: false) else { throw GateBlocked("Finish the current project action before upgrading its workflow.") }
        let root = DataRootResolver.dataRoot(of: home) ?? home
        guard let id = project.editorViewModel.pipelinePhaseRunCoordinator.beginMutation(projectRoot: root, label: "Production workflow upgrade") else {
            throw GateBlocked("The project is already changing. Wait for that operation to finish.")
        }
        return ProductionUpgradeLease(project: project, editor: project.editorViewModel, root: root, id: id)
    }

    private func requireProductionUpgradeLease(_ lease: ProductionUpgradeLease?) throws {
        guard let lease else { return }
        guard lease.editor.pipelinePhaseRunCoordinator.holdsMutation(projectRoot: lease.root, id: lease.id),
              productionUpgradeIsIdle(lease.project, ownedMutation: lease.id, notifyUser: false) else {
            throw GateBlocked("The project action changed while the upgrade review was open. Review it again.")
        }
    }

    private func releaseProductionUpgradeLease(_ lease: ProductionUpgradeLease?) {
        if let lease { lease.editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: lease.root, id: lease.id) }
    }

    private func productionResetPreview(projectURL: URL, source: ProductionWorkflowRecoveryMigration.Source,
                                        target: ProjectPackBinding) throws -> ProductionWorkflowRecoveryMigration.Intent? {
        guard ProductionWorkflowRecoveryMigration.isProductionTarget(target) else { return nil }
        _ = try ProjectIdentity.key(for: projectURL)
        try productionUpgradeProject(projectURL)?.checkpointForProductionUpgrade()
        return try ProductionWorkflowRecoveryMigration.preview(projectURL: projectURL,
            sourceRoot: productionUpgradeSourceRoot(projectURL), source: source, target: .pack(target))
    }

    func revealGeneratedAssetFromNotification(assetId: String?, projectURL: URL?) {
        NSApp.activate(ignoringOtherApps: true)
        guard let project = notificationTargetProject(assetId: assetId, projectURL: projectURL) else {
            if activeProject == nil {
                HomeWindowController.shared.showWindow(nil)
            }
            return
        }

        showEditor(for: project)
        project.windowControllers.first?.window?.makeKeyAndOrderFront(nil)

        guard let assetId,
              let asset = project.editorViewModel.mediaAssets.first(where: { $0.id == assetId }) else {
            return
        }

        let editor = project.editorViewModel
        editor.revealMediaTools()
        editor.selectMediaAsset(asset)
        editor.mediaPanelRevealAssetId = assetId
    }

    private func notificationTargetProject(assetId: String?, projectURL: URL?) -> VideoProject? {
        let openProjects = NSDocumentController.shared.documents.compactMap { $0 as? VideoProject }
        if let projectURL {
            return openProjects.first { Self.sameFile($0.fileURL, projectURL) }
        }
        if let assetId {
            return openProjects.first { project in
                project.editorViewModel.mediaAssets.contains { $0.id == assetId }
            }
        }
        return activeProject
    }

    private static func sameFile(_ lhs: URL?, _ rhs: URL) -> Bool {
        guard let lhs else { return false }
        return lhs.standardizedFileURL.path == rhs.standardizedFileURL.path
    }

    // MARK: - Project lifecycle

    func resume(_ intent: AppRelaunchIntent) {
        switch intent.kind {
        case .openProject:
            openProject(at: URL(fileURLWithPath: intent.value))
        case .createProject:
            createNewProject(format: intent.value)
        }
    }

    var canChooseNewProjectFormat: Bool {
        permitsNewProjectWork && NSApp.modalWindow == nil && NSApp.keyWindow?.isSheet != true
            && NSApp.keyWindow?.attachedSheet == nil
    }

    func startNewProject() {
        guard canChooseNewProjectFormat else { return }
        if let controller = NSApp.keyWindow?.windowController as? EditorWindowController {
            controller.editorViewModel.showNewProjectFormat = true
        } else {
            let home = HomeWindowController.shared
            if home.window?.isKeyWindow != true { home.showWindow(nil) }
            showHomeFormatSheet = true
        }
    }

    /// `format` is the chosen pack id (nil = generic), picked at the Welcome step. The editor reads the
    /// active format when its `projectURL` is set (in `makeWindowControllers`), so the package must be
    /// saved and `ngv.json` written BEFORE the windows are made — otherwise the project would open
    /// generic regardless of the choice. Hence: save → set format → show windows.
    func createNewProject(format: String?) {
        guard projectOpenAdmission.canOpen else { return }
        guard let format, !format.isEmpty else {
            presentNewProjectPanel(binding: nil)
            return
        }
        Task {
            do {
                _ = try await projectOpenAdmission.perform { [self] in
                    let progress = PackInstallProgress(packID: format)
                    progress.show()
                    defer { progress.close() }
                    let preparation = await PluginUpdateCenter.shared.prepareNewProject(packID: format)
                    try projectOpenAdmission.requireOpen()
                    switch preparation {
                    case .ready(let binding):
                        progress.close()
                        presentNewProjectPanel(binding: binding)
                    case .restartRequired(let binding):
                        progress.close()
                        offerNewProjectRestart(binding: binding, format: format)
                    case .unavailable(let reason):
                        progress.close()
                        notify(message: "Couldn't prepare the “\(format)” format", informative: reason)
                    }
                    return nil
                }
            } catch is CancellationError { }
            catch { self.notify(message: "Couldn't prepare the project", informative: error.localizedDescription) }
        }
    }

    private func presentNewProjectPanel(binding: ProjectPackBinding?) {
        guard projectOpenAdmission.canOpen else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.projectContentType]
        panel.nameFieldStringValue = Project.defaultProjectName
        panel.directoryURL = Project.storageDirectory
        panel.title = "New Project"
        panel.begin { response in
            guard response == .OK, let url = panel.url, self.projectOpenAdmission.canOpen else { return }
            let publication: UUID
            do { publication = try self.projectOpenAdmission.beginPublication() }
            catch { return }
            let doc = self.newProjectDocumentFactory?() ?? VideoProject()
            doc.fileURL = url
            doc.fileType = VideoProject.typeIdentifier
            NSDocumentController.shared.addDocument(doc)
            doc.save(to: url, ofType: VideoProject.typeIdentifier, for: .saveOperation) { error in
                defer { self.projectOpenAdmission.finishPublication(publication) }
                if let error {
                    // Don't leave a hidden, window-less document registered — drop it and surface why.
                    NSDocumentController.shared.removeDocument(doc)
                    if self.projectOpenAdmission.canOpen { NSAlert(error: error).runModal() }
                    return
                }
                do {
                    if let binding {
                        try ProjectPluginSettings.setActivePlugin(
                            binding,
                            projectURL: url
                        )
                    }
                    // A fresh UUID prevents a new project from inheriting a namesake's recovery data.
                    try ProjectIdentity.regenerate(at: url)
                    try doc.recordKnownPackageState(at: url)
                } catch {
                    NSDocumentController.shared.removeDocument(doc)
                    if self.projectOpenAdmission.canOpen { NSAlert(error: error).runModal() }
                    return
                }
                guard self.projectOpenAdmission.canOpen else { doc.close(); return }
                ProjectRegistry.shared.register(url)
                doc.makeWindowControllers()
                self.showEditor(for: doc)
            }
        }
    }

    func openProject(at url: URL, register: Bool = true, options: ProjectOpenOptions = .init()) {
        Task {
            do {
                try await openProjectAsync(at: url, register: register, options: options)
            } catch is CancellationError {
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    func openProjectsFromSystem(_ urls: [URL]) async -> NSApplication.DelegateReply {
        var reply: NSApplication.DelegateReply = .success
        for url in urls {
            do {
                if try await openProjectAsync(at: url) == nil {
                    reply = .cancel
                }
            } catch is CancellationError {
                reply = .cancel
            } catch {
                NSAlert(error: error).runModal()
                reply = .failure
            }
        }
        return reply
    }

    /// Returns nil when the project's format pack isn't available and the user didn't install it —
    /// the open is abandoned deliberately, so the caller must not treat it as an error.
    @discardableResult
    private func openProjectAsync(at url: URL, register: Bool = true, options: ProjectOpenOptions = .init()) async throws -> VideoProject? {
        try await projectOpenAdmission.perform {
            try await self.loadAndPresentProject(at: url, register: register, options: options)
        }
    }

    private func loadAndPresentProject(at url: URL, register: Bool, options: ProjectOpenOptions) async throws -> VideoProject? {
        try projectOpenAdmission.requireOpen()
        let resolved = url.standardizedFileURL
        if let existing = showExistingProject(at: resolved, register: register, options: options) {
            return existing
        }
        // Before the document exists: a pack project opened without its pack would come up generic
        // and could be SAVED that way, normalizing it to the wrong shape.
        guard await ensurePackAvailable(for: resolved) else { return nil }
        try projectOpenAdmission.requireOpen()
        let doc: VideoProject
        do {
            doc = try await VideoProject.load(from: resolved)
        } catch {
            try projectOpenAdmission.requireOpen()
            if ProjectPackMigration.request(for: resolved) != nil {
                if offerPendingUpgradeCancellation(
                    projectURL: resolved,
                    reason: error.localizedDescription
                ) {
                    return try await openProjectAsync(
                        at: resolved,
                        register: register,
                        options: options
                    )
                }
                return nil
            }
            if ProjectPackMigration.legacyTarget(for: resolved) != nil {
                offerLegacyUpgradeCancellation(
                    projectURL: resolved,
                    reason: error.localizedDescription
                )
                return nil
            }
            throw error
        }
        do { try projectOpenAdmission.requireOpen() }
        catch { doc.close(); throw error }
        if let existing = showExistingProject(at: resolved, register: register, options: options) {
            return existing
        }

        doc.makeWindowControllers()
        NSDocumentController.shared.addDocument(doc)
        showEditor(for: doc)
        if register { ProjectRegistry.shared.register(resolved) }
        apply(options, to: doc.editorViewModel)
        return doc
    }

    private func showExistingProject(at url: URL, register: Bool, options: ProjectOpenOptions) -> VideoProject? {
        if let existing = NSDocumentController.shared.documents
            .compactMap({ $0 as? VideoProject })
            .first(where: { Self.sameFile($0.fileURL, url) }) {
            showEditor(for: existing)
            if register { ProjectRegistry.shared.register(url) }
            apply(options, to: existing.editorViewModel)
            return existing
        }
        return nil
    }

    private func apply(_ options: ProjectOpenOptions, to editor: EditorViewModel) {
        if options.startTutorial {
            DispatchQueue.main.async { editor.tour.start(in: editor) }
        }
    }

    // MARK: - Format-pack gate

    typealias PackConfirmation = @MainActor (_ message: String, _ detail: String, _ action: String) -> Bool

    /// Make sure the project's declared pack is live, offering to fetch it when it isn't. Returns
    /// false when the project must stay closed — declining is a plain choice, not an error.
    func ensurePackAvailable(for projectURL: URL, confirmChange: PackConfirmation? = nil) async -> Bool {
        switch ProjectPackGate.evaluate(projectURL: projectURL) {
        case .satisfied:
            return true

        case .unreadable:
            notify(
                message: "The project format settings are unreadable",
                informative: "Restore ngv.json from a known-good project version, then open the project again. "
                    + "The project stays closed so its workflow cannot be changed."
            )
            return false

        case .inconsistent(let expected, let resolved):
            notify(
                message: "The project format settings conflict",
                informative: "The project declares “\(expected)” in this session but resolves "
                    + "“\(resolved)” on disk. Restore ngv.json from a known-good project version."
            )
            return false

        case .settingsMissing(let expected):
            notify(
                message: "The project format settings are missing",
                informative: "This session still declares “\(expected)”. Restore ngv.json from "
                    + "a known-good project version, then open the project again."
            )
            return false

        case .needsRestart(let binding):
            return resolvePackRestart(
                required: binding,
                projectURL: projectURL
            )

        case .legacyMigration(let target):
            let lease: ProductionUpgradeLease?
            do { lease = try acquireProductionUpgradeLease(projectURL: projectURL) }
            catch { NSAlert(error: error).runModal(); return false }
            defer { releaseProductionUpgradeLease(lease) }
            let reset: ProductionWorkflowRecoveryMigration.Intent?
            do { reset = try productionResetPreview(projectURL: projectURL, source: .legacyPack(target.id), target: target) }
            catch is CancellationError { return false }
            catch { NSAlert(error: error).runModal(); return false }
            guard confirm(
                message: "Upgrade this legacy \(target.id) project",
                informative: "NexGenVideo will migrate a Recovery copy to "
                    + "\(target.projectSchema). The saved project stays untouched until Save."
                    + (reset.map { "\n\n" + $0.explanation } ?? ""),
                action: "Upgrade"
            ) else { return false }
            do {
                try requireProductionUpgradeLease(lease)
                try ProjectPackMigration.scheduleLegacy(
                    projectURL: projectURL,
                    target: target,
                    productionReset: reset,
                    sourceRoot: productionUpgradeSourceRoot(projectURL)
                )
                return true
            } catch {
                NSAlert(error: error).runModal()
                return false
            }

        case .missing(let id):
            guard confirm(
                message: "Install the “\(id)” format pack",
                informative: "Install the format pack to open this project with its saved workflow. "
                    + "If you cancel, the project stays closed and unchanged.",
                action: "Install") else { return false }
            return await installPack(id: id, version: nil, for: projectURL)

        case .missingVersion(let id, let version):
            guard confirm(
                message: "Install “\(id)” \(version)",
                informative: "This project is pinned to that exact pack version. "
                    + "It stays closed until the version is installed.",
                action: "Install"
            ) else { return false }
            return await installPack(id: id, version: version, for: projectURL)

        case .incompatible(let id, let reason):
            if ProjectPackMigration.request(for: projectURL) != nil {
                return offerPendingUpgradeCancellation(
                    projectURL: projectURL,
                    reason: reason
                )
            }
            if ProjectPackMigration.legacyTarget(for: projectURL) != nil {
                offerLegacyUpgradeCancellation(
                    projectURL: projectURL,
                    reason: reason
                )
                return false
            }
            guard case .bound(let source) = ProjectPluginSettings.bindingResolution(
                projectURL: projectURL
            ) else {
                notify(
                    message: "The project format pack is incompatible",
                    informative: "\(reason) Restore or upgrade the project's format settings before opening it."
                )
                return false
            }
            if PluginGate.packVersionCheck(id: source.id, version: source.version) != nil,
               ProjectPackMigration.liveUpgradeOffer(source: source) != nil {
                return resolveProjectVersionConflict(required: source, projectURL: projectURL, confirmChange: confirmChange)
            }
            let approve: PackConfirmation = confirmChange ?? { self.confirm(message: $0, informative: $1, action: $2) }
            guard approve(
                "Install a compatible “\(id)” format pack",
                "\(reason) NexGenVideo will install the compatible pack if one is available. "
                    + "A production workflow change requires a separate review of its approval reset.",
                "Install") else { return false }
            return await installPack(
                id: id,
                version: nil,
                for: projectURL,
                upgradeFrom: source,
                confirmChange: confirmChange
            )
        }
    }

    private func resolveProjectVersionConflict(
        required: ProjectPackBinding,
        projectURL: URL,
        confirmChange: PackConfirmation? = nil
    ) -> Bool {
        guard case .bound(let source) = ProjectPluginSettings.bindingResolution(
            projectURL: projectURL
        ), source == required else {
            offerProjectRestart(
                required: required,
                active: PluginLoader.liveBinding(id: required.id),
                projectURL: projectURL
            )
            return false
        }
        let active = PluginLoader.liveBinding(id: source.id)
        let canOpenPinned = PluginGate.packVersionCheck(id: source.id, version: source.version) == nil
        if ProjectIdentity.existingKey(for: projectURL) != nil,
           let offer = ProjectPackMigration.liveUpgradeOffer(source: source) {
            let lease: ProductionUpgradeLease?
            do { lease = try acquireProductionUpgradeLease(projectURL: projectURL) }
            catch { NSAlert(error: error).runModal(); return false }
            defer { releaseProductionUpgradeLease(lease) }
            let reset: ProductionWorkflowRecoveryMigration.Intent?
            do { reset = try productionResetPreview(projectURL: projectURL, source: .pack(source), target: offer.target) }
            catch is CancellationError { return false }
            catch { NSAlert(error: error).runModal(); return false }
            let projectName = Self.projectName(projectURL)
            let packName = Self.packDisplayName(offer.target)
            let title = "Update “\(projectName)” to \(packName) \(offer.target.version)?"
            let detail = "“\(projectName)” uses \(packName) \(source.version). "
                + "NexGenVideo can update a protected copy and open it with "
                + "\(offer.target.version). The saved project remains unchanged until you save."
                + (reset.map { "\n\n" + $0.explanation } ?? "")
            let action = "Update and Open"
            if canOpenPinned {
                let alert = NSAlert()
                alert.alertStyle = .informational
                alert.messageText = title
                alert.accessoryView = Self.bodyText(detail)
                alert.addButton(withTitle: action)
                alert.addButton(withTitle: "Open with \(source.version)")
                alert.addButton(withTitle: "Cancel")
                let response = alert.runModal()
                if response == .alertSecondButtonReturn {
                    restartAndContinue(with: source, intent: .openProject(projectURL))
                }
                guard response == .alertFirstButtonReturn else { return false }
            } else {
                let approve: PackConfirmation = confirmChange ?? { self.confirm(message: $0, informative: $1, action: $2) }
                guard approve(title, detail, action) else { return false }
            }
            do {
                try requireProductionUpgradeLease(lease)
                ProjectPackMigration.commit(try ProjectPackMigration.prepareSchedule(
                    projectURL: projectURL,
                    source: source,
                    target: offer.target,
                    productionReset: reset,
                    sourceRoot: productionUpgradeSourceRoot(projectURL)
                ))
                return true
            } catch {
                NSAlert(error: error).runModal()
                return false
            }
        }
        offerProjectRestart(
            required: required,
            active: active,
            projectURL: projectURL
        )
        return false
    }

    private func resolvePackRestart(
        required: ProjectPackBinding,
        projectURL: URL
    ) -> Bool {
        switch ProjectPackMigration.restartResolution(
            required: required,
            projectURL: projectURL
        ) {
        case .pending(let request):
            return resolvePendingUpgradeRestart(
                request,
                projectURL: projectURL
            )
        case .legacy(let target):
            resolveLegacyUpgradeRestart(
                target,
                projectURL: projectURL
            )
            return false
        case .versionConflict(let binding):
            return resolveProjectVersionConflict(
                required: binding,
                projectURL: projectURL
            )
        }
    }

    struct PendingUpgradeRestartCopy: Equatable {
        let title: String
        let informative: String
    }

    static func pendingUpgradeRestartCopy(
        _ request: ProjectPackMigration.Request,
        projectURL: URL
    ) -> PendingUpgradeRestartCopy {
        let projectName = projectName(projectURL)
        let packName = packDisplayName(request.target)
        let cancellation = PluginGate.packVersionCheck(id: request.source.id, version: request.source.version) == nil
            ? "return to \(request.source.version)"
            : "return to \(request.source.version) and keep the project closed"
        return PendingUpgradeRestartCopy(
            title: "Finish upgrading “\(projectName)”",
            informative: "“\(projectName)” is upgrading \(packName) "
                + "\(request.source.version) to \(request.target.version). Restart to load "
                + "\(request.target.version), or cancel to \(cancellation). "
                + "The saved project remains unchanged until you save."
        )
    }

    private func resolvePendingUpgradeRestart(
        _ request: ProjectPackMigration.Request,
        projectURL: URL
    ) -> Bool {
        let copy = Self.pendingUpgradeRestartCopy(
            request,
            projectURL: projectURL
        )
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = copy.title
        alert.accessoryView = Self.bodyText(copy.informative)
        alert.addButton(withTitle: "Restart and Open")
        alert.addButton(withTitle: "Cancel Upgrade")
        alert.addButton(withTitle: "Keep Closed")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            restartAndContinue(
                with: request.target,
                intent: .openProject(projectURL)
            )
            return false
        case .alertSecondButtonReturn:
            return cancelPendingUpgrade(
                projectURL: projectURL,
                source: request.source
            )
        default:
            return false
        }
    }

    private func offerPendingUpgradeCancellation(
        projectURL: URL,
        reason: String
    ) -> Bool {
        guard let request = ProjectPackMigration.request(
            for: projectURL
        ) else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The project upgrade couldn't complete"
        alert.accessoryView = Self.bodyText(
            "\(reason) Cancel the upgrade to return to "
                + "\(request.source.id) \(request.source.version)."
        )
        alert.addButton(withTitle: "Cancel Upgrade")
        alert.addButton(withTitle: "Keep Closed")
        guard alert.runModal() == .alertFirstButtonReturn else {
            return false
        }
        return cancelPendingUpgrade(
            projectURL: projectURL,
            source: request.source
        )
    }

    private func resolveLegacyUpgradeRestart(
        _ target: ProjectPackBinding,
        projectURL: URL
    ) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Finish upgrading this legacy project"
        alert.accessoryView = Self.bodyText(
            "Restart to load \(target.id) \(target.version), "
                + "or cancel the pending upgrade."
        )
        alert.addButton(withTitle: "Restart")
        alert.addButton(withTitle: "Cancel Upgrade")
        alert.addButton(withTitle: "Keep Closed")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            restartAndContinue(
                with: target,
                intent: .openProject(projectURL)
            )
        case .alertSecondButtonReturn:
            ProjectPackMigration.cancel(projectURL: projectURL)
        default:
            break
        }
    }

    private func offerLegacyUpgradeCancellation(
        projectURL: URL,
        reason: String
    ) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The legacy project upgrade couldn't complete"
        alert.accessoryView = Self.bodyText(
            "\(reason) The saved legacy project is untouched."
        )
        alert.addButton(withTitle: "Cancel Upgrade")
        alert.addButton(withTitle: "Keep Closed")
        if alert.runModal() == .alertFirstButtonReturn {
            ProjectPackMigration.cancel(projectURL: projectURL)
        }
    }

    private func cancelPendingUpgrade(
        projectURL: URL,
        source: ProjectPackBinding
    ) -> Bool {
        ProjectPackMigration.cancel(projectURL: projectURL)
        if let blocked = PluginGate.packVersionCheck(id: source.id, version: source.version) {
            notify(message: "The project upgrade was cancelled",
                   informative: "\(blocked.reason) The saved project is unchanged.")
            return false
        }
        switch ProjectPackGate.evaluate(projectURL: projectURL) {
        case .satisfied:
            return true
        case .needsRestart(_):
            offerProjectRestart(
                required: source,
                active: PluginLoader.liveBinding(id: source.id),
                projectURL: projectURL
            )
        default:
            notify(
                message: "The project upgrade was cancelled",
                informative: "Reopen the project with "
                    + "\(source.id) \(source.version)."
            )
        }
        return false
    }

    /// Fetch + install the pack through the same catalog resolution the plugin picker uses, then
    /// re-run the gate — an install that only lands on disk still can't open the project.
    private func installPack(
        id: String,
        version: String?,
        for projectURL: URL,
        upgradeFrom source: ProjectPackBinding? = nil,
        confirmChange: PackConfirmation? = nil
    ) async -> Bool {
        let progress = PackInstallProgress(packID: id)
        progress.show()
        // Explicit closes keep the panel from floating over an alert; the defer catches a future
        // early return that forgets one.
        defer { progress.close() }

        let manager = PluginManager()
        await manager.refresh()

        let entry: PluginCatalog.Entry?
        if let source, PluginGate.packVersionCheck(id: source.id, version: source.version) != nil {
            entry = PluginManager.upgradeEntry(for: source, catalog: manager.catalog, appVersion: AppVersion.marketing)
        } else {
            entry = version.flatMap { requiredVersion in
                manager.catalog.first { $0.id == id && $0.version == requiredVersion }
            } ?? source.flatMap { _ in
                PluginManager.selectCompatiblePerPack(
                    manager.catalog, appVersion: AppVersion.marketing
                ).first { $0.id == id }
            } ?? Self.catalogEntry(id: id, rows: manager.rows(activePluginName: nil))
        }
        guard let entry else {
            progress.close()
            if let source, let blocked = PluginGate.packVersionCheck(id: source.id, version: source.version) {
                let detail = manager.catalogState == .offline
                    ? "The plugin library is unreachable. Reconnect and open the project again."
                    : "No compatible update is available in the plugin library yet."
                notify(message: blocked.reason, informative: "\(detail) The saved project is unchanged.")
                return false
            }
            notify(message: "Couldn't install the “\(id)” format pack",
                   informative: manager.catalogState == .offline
                       ? "The plugin library is unreachable. Reconnect, then open the project again."
                       : "It isn't in the plugin library for this version of NexGenVideo.")
            return false
        }
        let upgradeTarget = source.flatMap { _ in
            ProjectPackBinding(
                id: entry.id,
                version: entry.version,
                projectSchema: entry.projectSchema
            )
        }
        let targetIsInstalled = upgradeTarget.flatMap {
            PluginLoader.usableInstalledInfo(for: $0)
        } != nil
        if !targetIsInstalled {
            guard await manager.install(entry) else {
                progress.close()
                notify(message: "Couldn't install the “\(id)” format pack",
                       informative: manager.lastError ?? "The install didn't complete.")
                return false
            }
        }
        progress.close()

        if let source {
            guard let target = upgradeTarget,
                  target.id == source.id, target != source,
                  let installed = PluginLoader.usableInstalledInfo(for: target),
                  ProjectPackMigration.upgradeKind(source: source, target: target) == .bindingOnly
                    || installed.info.migratesFrom.contains(source.projectSchema) else {
                notify(
                    message: "This project can't use the installed format-pack update",
                    informative: "The saved project is untouched. Install a pack that declares "
                        + "a compatible upgrade from \(source.projectSchema)."
                )
                return false
            }
            if PluginGate.packVersionCheck(id: source.id, version: source.version) != nil {
                return resolveProjectVersionConflict(required: source, projectURL: projectURL, confirmChange: confirmChange)
            }
            let lease: ProductionUpgradeLease?
            do { lease = try acquireProductionUpgradeLease(projectURL: projectURL) }
            catch { NSAlert(error: error).runModal(); return false }
            defer { releaseProductionUpgradeLease(lease) }
            let reset: ProductionWorkflowRecoveryMigration.Intent?
            do { reset = try productionResetPreview(projectURL: projectURL, source: .pack(source), target: target) }
            catch is CancellationError { return false }
            catch { NSAlert(error: error).runModal(); return false }
            if let reset, !confirm(message: "Upgrade this production workflow", informative: reset.explanation,
                                   action: "Upgrade Project") { return false }
            do {
                try requireProductionUpgradeLease(lease)
                ProjectPackMigration.commit(try ProjectPackMigration.prepareSchedule(
                    projectURL: projectURL,
                    source: source,
                    target: target,
                    productionReset: reset,
                    sourceRoot: productionUpgradeSourceRoot(projectURL)
                ))
            } catch {
                NSAlert(error: error).runModal()
                return false
            }
        }

        switch ProjectPackGate.evaluate(projectURL: projectURL) {
        case .satisfied:
            return true
        case .unreadable:
            notify(
                message: "The project format settings are unreadable",
                informative: "Restore ngv.json from a known-good project version, then open the project again."
            )
            return false
        case .inconsistent:
            notify(
                message: "The project format settings conflict",
                informative: "Restore ngv.json from a known-good project version, then open the project again."
            )
            return false
        case .settingsMissing:
            notify(
                message: "The project format settings are missing",
                informative: "Restore ngv.json from a known-good project version, then open the project again."
            )
            return false
        case .needsRestart(let binding):
            return resolvePackRestart(
                required: binding,
                projectURL: projectURL
            )
        case .legacyMigration:
            return await ensurePackAvailable(for: projectURL)
        case .missing, .missingVersion, .incompatible:
            notify(message: "Couldn't install the “\(id)” format pack",
                   informative: "It installed but didn't come online. Restart NexGenVideo and open the project again.")
            return false
        }
    }

    /// The catalog entry to install for `id`, reusing the picker's merged rows (version selection,
    /// app-version gate, update detection) instead of re-deriving any of it.
    private static func catalogEntry(id: String, rows: [PluginRow]) -> PluginCatalog.Entry? {
        guard let status = rows.first(where: { $0.id == id })?.status else { return nil }
        switch status {
        case .available(let entry): return entry
        case .incompatible(_, let reinstall): return reinstall
        // Installed yet not live (the gate sent us here) — only a newer build can change that.
        case .installed(_, let update): return update
        case .updatePendingRestart, .unavailable: return nil
        }
    }

    private func offerNewProjectRestart(
        binding: ProjectPackBinding,
        format: String
    ) {
        let packName = Self.packDisplayName(binding)
        let informative: String
        if let active = PluginLoader.liveBinding(id: binding.id),
           active != binding {
            informative = "\(packName) \(active.version) is currently active. Restart NexGenVideo "
                + "to switch to \(binding.version). Project setup will continue automatically."
        } else {
            informative = "\(packName) \(binding.version) is installed. Restart NexGenVideo to "
                + "activate it. Project setup will continue automatically."
        }
        guard confirm(
            message: "Restart to create a \(packName) project",
            informative: informative,
            action: "Restart and Continue"
        ) else { return }
        restartAndContinue(
            with: binding,
            intent: .createProject(format: format)
        )
    }

    private func offerProjectRestart(
        required: ProjectPackBinding,
        active: ProjectPackBinding?,
        projectURL: URL
    ) {
        let projectName = Self.projectName(projectURL)
        if let blocked = PluginGate.packVersionCheck(id: required.id, version: required.version) {
            notify(message: "“\(projectName)” needs a compatible format pack",
                   informative: "\(blocked.reason) The installed pack cannot upgrade this project. The saved project is unchanged.")
            return
        }
        let packName = Self.packDisplayName(required)
        let informative: String
        let action: String
        if let active, active != required {
            informative = "“\(projectName)” uses \(packName) \(required.version), but "
                + "\(active.version) is currently active. A compatible project upgrade isn't "
                + "available. Restart NexGenVideo to switch versions. "
                + "The project will open automatically afterward."
            action = "Open with \(required.version)"
        } else {
            informative = "“\(projectName)” uses \(packName) \(required.version). Restart "
                + "NexGenVideo to activate it. The project will open automatically afterward."
            action = "Restart and Open"
        }
        guard confirm(
            message: "Restart to open “\(projectName)”",
            informative: informative,
            action: action
        ) else { return }
        restartAndContinue(
            with: required,
            intent: .openProject(projectURL)
        )
    }

    private func restartAndContinue(
        with binding: ProjectPackBinding,
        intent: AppRelaunchIntent
    ) {
        AppRelaunch.now {
            PluginLoader.requestVersionForNextLaunch(
                id: binding.id,
                version: binding.version
            )
            AppRelaunchIntentStore.save(intent)
        }
    }

    private static func packDisplayName(
        _ binding: ProjectPackBinding
    ) -> String {
        guard let displayName = PluginLoader.installedInfo(
            id: binding.id,
            version: binding.version
        )?.info.displayName.trimmingCharacters(
            in: .whitespacesAndNewlines
        ), !displayName.isEmpty else { return binding.id }
        return displayName
    }

    private static func projectName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }

    private func confirm(message: String, informative: String, action: String) -> Bool {
        confirmationAlert(message: message, informative: informative, action: action).runModal() == .alertFirstButtonReturn
    }

    private func confirmationAlert(message: String, informative: String, action: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = message
        alert.accessoryView = Self.bodyText(informative)
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    /// The alert body as a label we own. `NSAlert.informativeText` hyphenates, which chops identifiers
    /// mid-word ("musi-cvideo") — unacceptable for a name the user has to recognize and retype.
    /// Hyphenation off, wrap on word boundaries only.
    static func bodyText(_ text: String) -> NSView {
        let width = AppTheme.ComponentSize.alertBodyTextWidth
        let style = NSMutableParagraphStyle()
        style.hyphenationFactor = 0
        style.lineBreakMode = .byWordWrapping
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let attributed = NSAttributedString(string: text, attributes: [
            .paragraphStyle: style,
            .font: font,
            .foregroundColor: AppTheme.Text.systemSecondary,
        ])
        let label = NSTextField(labelWithAttributedString: attributed)
        label.lineBreakMode = .byWordWrapping
        label.usesSingleLineMode = false
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = width
        label.cell?.wraps = true
        label.cell?.usesSingleLineMode = false
        label.cell?.isScrollable = false
        let measuredHeight = attributed.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        let cellHeight = label.cell?.cellSize(
            forBounds: NSRect(
                x: AppTheme.Spacing.none,
                y: AppTheme.Spacing.none,
                width: width,
                height: .greatestFiniteMagnitude
            )
        ).height ?? measuredHeight
        label.frame = NSRect(
            x: AppTheme.Spacing.none,
            y: AppTheme.Spacing.none,
            width: width,
            height: ceil(max(measuredHeight, cellHeight))
        )
        return label
    }

    private func notify(message: String, informative: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.accessoryView = Self.bodyText(informative)
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    func openProjectFromPanel() {
        guard projectOpenAdmission.canOpen else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.projectContentType]
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Open Project"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            AppState.shared.openProject(at: url)
        }
    }

    private static let projectContentType: UTType = {
        UTType(Project.typeIdentifier)
            ?? UTType(filenameExtension: Project.fileExtension, conformingTo: .package)
            ?? .package
    }()

    @ObservationIgnored var newProjectDocumentFactory: (@MainActor () -> VideoProject)?

    private let projectOpenAdmission = ProjectOpenAdmission()
    var showHomeFormatSheet = false

    var permitsNewProjectWork: Bool { projectOpenAdmission.canOpen }

    func confirmProjectTerminationAndDrain() async {
        await projectOpenAdmission.confirmTerminationAndDrain()
    }

}
