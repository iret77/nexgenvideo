import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

struct ProductionWorkflowInitializationTests {
    @Test func legacyFallbackCannotHideContentInsideTheListedPlaceholderDirectory() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try ProjectScaffold.initProject(home: home, name: "Retained production", mode: .generic)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        let placeholder = root.appendingPathComponent("shotlist/.gitkeep")
        try FileManager.default.moveItem(at: placeholder, to: home.appendingPathComponent("scaffold-placeholder"))
        try FileManager.default.createDirectory(at: placeholder, withIntermediateDirectories: true)
        let retained = Data("retained creative content".utf8)
        let artifact = placeholder.appendingPathComponent("retained.json")
        try retained.write(to: artifact)
        let fallback = home.appendingPathComponent("shotlist/.gitkeep")
        try FileManager.default.createDirectory(at: fallback.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: fallback)
        let gateURL = root.appendingPathComponent(PipelineLayout.gatesFile)
        let gates = try Data(contentsOf: gateURL)
        #expect(throws: GateBlocked.self) {
            try PhaseContractRuntime.initializeWorkflowState(dataRoot: root, workflow: HostWorkflowKey.core(.current))
        }
        #expect(try Data(contentsOf: gateURL) == gates)
        #expect(try Data(contentsOf: artifact) == retained)
        #expect(try Data(contentsOf: fallback).isEmpty)
    }
    @Test func actualScaffoldInitializesNewProductionWithItsEmptyPlaceholders() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try ProjectScaffold.initProject(home: home, name: "New production", mode: .generic)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("shotlist").path) == [".gitkeep"])
        try PhaseContractRuntime.initializeWorkflowState(dataRoot: root, workflow: HostWorkflowKey.core(.current))
        let gates = try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile)
        #expect(Set(gates.gates.keys) == Set(["project_init", "brief", "production_design", "treatment", "script",
            "storyboard", "shot_planning", "bible", "shotlist", "sanity", "frames", "render_review", "render"]))
        #expect(gates.gates.values.allSatisfy { !$0.approved && $0.notes == nil })
        #expect(try Data(contentsOf: root.appendingPathComponent("shotlist/.gitkeep")).isEmpty)
        let gateBytes = try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile))
        let namespaceURL = root.appendingPathComponent(ProductionOutputNamespace.relativePath)
        let namespaceBytes = try Data(contentsOf: namespaceURL)
        try PhaseContractRuntime.initializeWorkflowStateIfNeeded(dataRoot: root, workflow: HostWorkflowKey.core(.current))
        #expect(try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) == gateBytes)
        #expect(try Data(contentsOf: namespaceURL) == namespaceBytes)
    }

    @Test func incompleteScaffoldRetriesAndFailedNamespaceRollsBackGateReplacement() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try ProjectScaffold.initProject(home: home, name: "Interrupted production", mode: .generic)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        let gateURL = root.appendingPathComponent(PipelineLayout.gatesFile)
        let gates = try Data(contentsOf: gateURL)
        let path = ProductionOutputNamespace.relativePath
        let namespaceURL = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: namespaceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let invalid = Data("invalid namespace".utf8)
        try invalid.write(to: namespaceURL)
        #expect(throws: (any Error).self) {
            try PhaseContractRuntime.initializeWorkflowStateIfNeeded(dataRoot: root, workflow: HostWorkflowKey.core(.current))
        }
        #expect(try Data(contentsOf: gateURL) == gates)
        #expect(try Data(contentsOf: namespaceURL) == invalid)
        try FileManager.default.moveItem(at: namespaceURL, to: home.appendingPathComponent("rejected-namespace"))
        try PhaseContractRuntime.initializeWorkflowStateIfNeeded(dataRoot: root, workflow: HostWorkflowKey.core(.current))
        try PhaseContractRuntime.requireInitializedWorkflowState(dataRoot: root, workflow: HostWorkflowKey.core(.current))
        #expect(try Data(contentsOf: gateURL) != gates)
    }

    @Test(arguments: ["shotlist.v1.json", ".gitkeep", ".retained-shot.json"])
    func existingShotContentCannotBeDiscardedDuringInitialization(name: String) throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try ProjectScaffold.initProject(home: home, name: "Existing production", mode: .generic)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        let retained = Data("retained creative content".utf8)
        let artifact = root.appendingPathComponent("shotlist/" + name)
        try retained.write(to: artifact)
        let gateURL = root.appendingPathComponent(PipelineLayout.gatesFile)
        let originalGates = try Data(contentsOf: gateURL)
        do {
            try PhaseContractRuntime.initializeWorkflowState(dataRoot: root, workflow: HostWorkflowKey.core(.current))
            Issue.record("Existing creative content bypassed the explicit Recovery-copy upgrade")
        } catch let error as GateBlocked {
            #expect(error.message == "Existing creative artifacts require an explicit Recovery-copy upgrade.")
        }
        #expect(try Data(contentsOf: gateURL) == originalGates)
        #expect(try Data(contentsOf: artifact) == retained)
    }
    @Test @MainActor func actualTrustedStartPublishesOnlyItsWorkingCopyAndCanBeAwaited() async throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".ngv")
        try Fixtures.prepareProjectPackage(at: home)
        defer { try? FileManager.default.removeItem(at: home) }
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        let editor = EditorViewModel(agentService: AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeReadinessOverride: { .upstream("The startup unit fixture does not launch an agent runtime.") }))
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        let working = try #require(editor.workingRoot)
        #expect(editor.declaredProductionContract == .current)
        #expect(DataRootResolver.dataRoot(of: working) == nil)
        editor.startProduction()
        await editor.waitForProductionStartup()
        let root = try #require(DataRootResolver.dataRoot(of: working))
        try PhaseContractRuntime.requireInitializedWorkflowState(dataRoot: root, workflow: HostWorkflowKey.core(.current))
        #expect(!editor.productionStarting)
        #expect(editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil)
        #expect(DataRootResolver.dataRoot(of: home) == nil)
    }

    @Test @MainActor func closeAfterActualStartupPreparationCannotPublishOrRecreateTheWorkingCopy() async throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".ngv")
        try Fixtures.prepareProjectPackage(at: home)
        defer { try? FileManager.default.removeItem(at: home) }
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        let editor = EditorViewModel(agentService: AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeReadinessOverride: { .upstream("The startup unit fixture does not launch an agent runtime.") }))
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        let working = try #require(editor.workingRoot)
        var reachedPreparation = false
        editor.productionStartupPreparationBarrier = {
            reachedPreparation = true
            try await Task.sleep(for: .seconds(30))
        }
        editor.startProduction()
        for _ in 0..<2000 where !reachedPreparation { try await Task.sleep(for: .milliseconds(5)) }
        try #require(reachedPreparation)
        #expect(DataRootResolver.dataRoot(of: working) == nil)
        editor.releaseWorkingCopy()
        let close = try #require(editor.cancelProductionStartupForClose())
        await close.value
        #expect(editor.workingRoot == nil)
        #expect(!editor.productionStarting)
        #expect(DataRootResolver.dataRoot(of: working) == nil)
        #expect(DataRootResolver.dataRoot(of: home) == nil)
    }

    @Test @MainActor func sourceEditAtTheFinalStartupBoundaryRefusesThePreparedScaffold() async throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".ngv")
        try Fixtures.prepareProjectPackage(at: home)
        defer { try? FileManager.default.removeItem(at: home) }
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        let editor = EditorViewModel(agentService: AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeReadinessOverride: { .upstream("The startup unit fixture does not launch an agent runtime.") }))
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        let working = try #require(editor.workingRoot)
        let declarationURL = working.appendingPathComponent("ngv.json")
        let original = try Data(contentsOf: declarationURL)
        defer { try? original.write(to: declarationURL, options: .atomic) }
        var reachedPreparation = false
        editor.productionStartupPreparationBarrier = {
            reachedPreparation = true
            var json = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
            json["startupFixtureChange"] = true
            try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]).write(to: declarationURL, options: .atomic)
        }
        editor.startProduction()
        await editor.waitForProductionStartup()
        #expect(reachedPreparation)
        #expect(!editor.productionStarting)
        #expect(editor.mediaPanelToast != nil)
        #expect(DataRootResolver.dataRoot(of: working) == nil)
        #expect(!FileManager.default.fileExists(atPath: working.appendingPathComponent("pipeline/" + ProductionOutputNamespace.relativePath).path))
        #expect(try Data(contentsOf: declarationURL) != original)
    }

    @Test @MainActor func reopeningTheSameProjectCannotAdoptItsPreviousSessionsPreparedStart() async throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".ngv")
        try Fixtures.prepareProjectPackage(at: home)
        defer { try? FileManager.default.removeItem(at: home) }
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        let editor = EditorViewModel(agentService: AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeReadinessOverride: { .upstream("The startup unit fixture does not launch an agent runtime.") }))
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        let generation = try #require(editor.openWorkingCopyGeneration)
        var reachedPreparation = false
        editor.productionStartupPreparationBarrier = {
            reachedPreparation = true
            editor.releaseWorkingCopy()
            editor.projectURL = nil
            editor.projectURL = home
        }
        editor.startProduction()
        await editor.waitForProductionStartup()
        #expect(reachedPreparation)
        #expect(editor.openWorkingCopyGeneration != generation)
        let reopened = try #require(editor.workingRoot)
        #expect(DataRootResolver.dataRoot(of: reopened) == nil)
        #expect(DataRootResolver.dataRoot(of: home) == nil)
    }

    @Test @MainActor func plainProjectStartsProductionInItsWorkingCopyOnly() async throws {
        let home = try plainPackage()
        defer { try? FileManager.default.removeItem(at: home) }
        let saved = try Data(contentsOf: home.appendingPathComponent(ProjectPluginSettings.filename))
        let editor = startupEditor()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        #expect(editor.declaredProductionContract == nil && editor.canChangeFormat)
        editor.startProduction()
        await editor.waitForProductionStartup()
        #expect(editor.mediaPanelToast == nil)
        let working = try #require(editor.workingRoot)
        let root = try #require(DataRootResolver.dataRoot(of: working))
        #expect(editor.declaredProductionContract == .current && !editor.canChangeFormat)
        #expect(ProjectPluginSettings.productionContractResolution(projectURL: working) == .bound(.current))
        #expect(ProjectPluginSettings.bindingResolution(projectURL: working) == .absent)
        #expect(try ProductionKnowledgePinStoreV1.load(dataRoot: root)?.revision == .v3_6_0)
        try PhaseContractRuntime.requireInitializedWorkflowState(dataRoot: root, workflow: .core(.current))
        #expect(try Data(contentsOf: home.appendingPathComponent(ProjectPluginSettings.filename)) == saved)
        #expect(DataRootResolver.dataRoot(of: home) == nil)
    }

    @Test @MainActor func productionStartedBeforeACrashIsRecoveredAndCanBeSaved() async throws {
        let home = try plainPackage()
        let key = try ProjectIdentity.key(for: home)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: home) }
        let crashed = startupEditor()
        crashed.projectURL = home
        crashed.startProduction()
        await crashed.waitForProductionStartup()
        let working = try #require(crashed.workingRoot)
        let gates = try Data(contentsOf: working.appendingPathComponent("pipeline/" + PipelineLayout.gatesFile))

        let document = try await VideoProject.load(from: home, agentService: startupAgent())
        document.makeWindowControllers()
        defer { document.close() }
        let editor = document.editorViewModel
        #expect(editor.recoveredUnsavedWork && editor.workingRoot == working)
        #expect(editor.declaredProductionContract == .current && editor.hasProductionPipeline)
        #expect(try Data(contentsOf: working.appendingPathComponent("pipeline/" + PipelineLayout.gatesFile)) == gates)
        _ = try ProjectPackGate.requireLiveMutation(projectURL: working, declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        editor.keepRecoveredWork()
        let saveError: (any Error)? = await withCheckedContinuation { continuation in
            document.save(to: home, ofType: VideoProject.typeIdentifier, for: .saveOperation) { continuation.resume(returning: $0) }
        }
        #expect(saveError == nil)
        #expect(ProjectPluginSettings.productionContractResolution(projectURL: home) == .bound(.current))
        let savedRoot = try #require(DataRootResolver.dataRoot(of: home))
        try PhaseContractRuntime.requireInitializedWorkflowState(dataRoot: savedRoot, workflow: .core(.current))
    }

    @Test @MainActor func productionStartedAfterRemovingTheSavedFormatPackIsRecovered() async throws {
        let home = try plainPackage()
        let key = try ProjectIdentity.key(for: home)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: home) }
        try CurrentMusicvideoFixture.load()
        try ProjectPluginSettings.setActivePlugin(CurrentMusicvideoFixture.binding, projectURL: home)
        let crashed = startupEditor()
        crashed.projectURL = home
        crashed.setActivePlugin(nil)
        crashed.startProduction()
        await crashed.waitForProductionStartup()
        #expect(crashed.hasProductionPipeline)

        let editor = startupEditor()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        #expect(editor.recoveredUnsavedWork && editor.hasProductionPipeline)
        #expect(editor.declaredPluginName == nil && editor.declaredPluginBinding == nil && editor.activePluginName == nil)
        #expect(editor.declaredProductionContract == .current)
    }

    @Test @MainActor func crashBeforeTheContractAfterRemovingTheSavedFormatPackIsRecovered() throws {
        let home = try plainPackage()
        let key = try ProjectIdentity.key(for: home)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: home) }
        try CurrentMusicvideoFixture.load()
        try ProjectPluginSettings.setActivePlugin(CurrentMusicvideoFixture.binding, projectURL: home)
        let crashed = startupEditor()
        crashed.projectURL = home
        crashed.setActivePlugin(nil)
        try ProjectWorkingCopy.markDirty(key: key)

        let editor = startupEditor()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        #expect(editor.recoveredUnsavedWork && editor.canChangeFormat)
        #expect(editor.declaredPluginName == nil && editor.declaredPluginBinding == nil)
    }

    @Test(arguments: [false, true]) @MainActor
    func formatChosenBeforeTheFirstSaveSurvivesCrashes(exportedBefore: Bool) async throws {
        let home = try plainPackage(exportedBefore: exportedBefore)
        let key = try ProjectIdentity.key(for: home)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: home) }
        try CurrentMusicvideoFixture.load()
        let binding = try CurrentMusicvideoFixture.binding
        let saved = try Data(contentsOf: home.appendingPathComponent(ProjectPluginSettings.filename))
        let crashed = startupEditor()
        crashed.projectURL = home
        let working = try #require(crashed.workingRoot)
        try UnsavedFormatChoice.choose(binding, workingCopy: working, packageURL: home, key: key)
        try ProjectWorkingCopy.markDirty(key: key)
        #expect(ProjectWorkingCopy.recoveryWithChosenPack(for: home) == working)

        let chosen = startupEditor()
        chosen.projectURL = home
        #expect(chosen.recoveredUnsavedWork && chosen.declaredPluginBinding == binding && chosen.activePluginName == binding.id)
        #expect(!chosen.hasProductionPipeline && chosen.canChangeFormat)
        chosen.startProduction()
        await chosen.waitForProductionStartup()
        #expect(chosen.hasProductionPipeline)

        let editor = startupEditor()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        #expect(editor.recoveredUnsavedWork && editor.hasProductionPipeline)
        #expect(editor.declaredPluginBinding == binding && editor.declaredProductionContract == nil)
        #expect(FileManager.default.fileExists(atPath: working.appendingPathComponent("pipeline/delivery/job.json").path) == exportedBefore)
        #expect(try Data(contentsOf: home.appendingPathComponent(ProjectPluginSettings.filename)) == saved)
        try ProjectWorkingCopy.persist(key: key, to: home)
        ProjectWorkingCopy.markSaved(key: key)
        #expect(ProjectPluginSettings.bindingResolution(projectURL: home) == .bound(binding))
        #expect(ProjectWorkingCopy.recoveryWithChosenPack(for: home) == nil)
    }

    @Test @MainActor func onlyTheRecordedFormatChoiceIsRecovered() throws {
        let home = try plainPackage()
        let key = try ProjectIdentity.key(for: home)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: home) }
        try CurrentMusicvideoFixture.load()
        let binding = try CurrentMusicvideoFixture.binding
        let other = try #require(ProjectPackBinding(id: binding.id, version: "0.7.3", projectSchema: binding.projectSchema))
        let opened = try ProjectWorkingCopy.open(key: key, packageURL: home)
        try UnsavedFormatChoice.choose(binding, workingCopy: opened.home, packageURL: home, key: key)
        try ProjectWorkingCopy.markDirty(key: key)
        #expect(try ProjectWorkingCopy.recoverableDirtyHome(for: home) == opened.home)
        try ProjectPluginSettings.setActivePlugin(other, projectURL: opened.home)
        #expect(throws: ProjectWorkingCopy.PersistError.self) { try ProjectWorkingCopy.open(key: key, packageURL: home) }

        // Discarded work takes its record along: the same format in a later copy is no longer proven.
        ProjectWorkingCopy.discard(key: key)
        let later = try ProjectWorkingCopy.open(key: key, packageURL: home)
        try ProjectPluginSettings.setActivePlugin(binding, projectURL: later.home)
        try ProjectWorkingCopy.markDirty(key: key)
        #expect(throws: ProjectWorkingCopy.PersistError.self) { try ProjectWorkingCopy.open(key: key, packageURL: home) }
    }

    @Test @MainActor func startNeverOverwritesProductionFilesWhoseProjectFileIsDamaged() async throws {
        let home = try plainPackage()
        let key = try ProjectIdentity.key(for: home)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: home) }
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        let editor = startupEditor()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        editor.startProduction()
        await editor.waitForProductionStartup()
        let working = try #require(editor.workingRoot)
        let gates = working.appendingPathComponent("pipeline/" + PipelineLayout.gatesFile)
        let project = working.appendingPathComponent("pipeline/" + PipelineLayout.projectFile)
        try Data("retained gates".utf8).write(to: gates)
        try Data("damaged".utf8).write(to: project)

        let reopened = startupEditor()
        reopened.projectURL = home
        defer { reopened.releaseWorkingCopy() }
        #expect(reopened.recoveredUnsavedWork && !reopened.hasProductionPipeline)
        reopened.startProduction()
        await reopened.waitForProductionStartup()
        #expect(reopened.mediaPanelToast != nil && !reopened.hasProductionPipeline)
        #expect(try Data(contentsOf: gates) == Data("retained gates".utf8))
        #expect(try Data(contentsOf: project) == Data("damaged".utf8))
    }

    @Test @MainActor func recoveredProductionWithoutAReadableProjectFileIsRefused() async throws {
        let home = try plainPackage()
        let key = try ProjectIdentity.key(for: home)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: home) }
        let crashed = startupEditor()
        crashed.projectURL = home
        crashed.startProduction()
        await crashed.waitForProductionStartup()
        let working = try #require(crashed.workingRoot)
        let gates = working.appendingPathComponent("pipeline/" + PipelineLayout.gatesFile)
        let saved = try Data(contentsOf: gates)
        try Data("damaged".utf8).write(to: working.appendingPathComponent("pipeline/" + PipelineLayout.projectFile))
        #expect(throws: ProjectWorkingCopy.PersistError.self) { try ProjectWorkingCopy.open(key: key, packageURL: home) }
        #expect(try Data(contentsOf: gates) == saved)
    }

    @Test @MainActor func refreshDuringTheStartDoesNotCallTheAgent() async throws {
        let home = try plainPackage()
        defer { try? FileManager.default.removeItem(at: home) }
        let editor = startupEditor()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        var errorDuringStart: AgentStreamError?
        editor.productionStartupPreparationBarrier = { [weak editor] in
            await editor?.refreshEngineState()
            errorDuringStart = editor?.agentService.streamError
        }
        editor.startProduction()
        await editor.waitForProductionStartup()
        #expect(errorDuringStart == nil)
        #expect(editor.hasProductionPipeline)
    }

    @Test(arguments: [false, true]) @MainActor
    func crashBetweenTheContractAndItsPipelineCanStartAgain(exportedBefore: Bool) async throws {
        let home = try plainPackage(exportedBefore: exportedBefore)
        let key = try ProjectIdentity.key(for: home)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: home) }
        let opened = try ProjectWorkingCopy.open(key: key, packageURL: home)
        try ProjectWorkingCopy.markDirty(key: key)
        try FileManager.default.createDirectory(at: opened.home.appendingPathComponent(DataRootResolver.pipelineDirname),
            withIntermediateDirectories: true)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: opened.home)

        let editor = startupEditor()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        #expect(editor.recoveredUnsavedWork && editor.declaredProductionContract == .current)
        #expect(!editor.hasProductionPipeline && !editor.canChangeFormat)
        editor.startProduction()
        await editor.waitForProductionStartup()
        let root = try #require(DataRootResolver.dataRoot(of: opened.home))
        try PhaseContractRuntime.requireInitializedWorkflowState(dataRoot: root, workflow: .core(.current))
    }

    @Test @MainActor func recoveredContractWithoutItsInitializedProductionIsRefused() throws {
        let home = try plainPackage()
        let key = try ProjectIdentity.key(for: home)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: home) }
        let opened = try ProjectWorkingCopy.open(key: key, packageURL: home)
        _ = try ProjectScaffold.initProject(home: opened.home, name: "Uninitialized", mode: .generic)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: opened.home)
        try ProjectWorkingCopy.markDirty(key: key)
        #expect(throws: ProjectWorkingCopy.PersistError.self) { try ProjectWorkingCopy.open(key: key, packageURL: home) }
    }

    @Test @MainActor func failedPlainStartLeavesNoProductionBehind() async throws {
        let home = try plainPackage()
        defer { try? FileManager.default.removeItem(at: home) }
        let editor = startupEditor()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        editor.productionStartupPreparationBarrier = { throw GateBlocked("The startup fixture stops here.") }
        editor.startProduction()
        await editor.waitForProductionStartup()
        let working = try #require(editor.workingRoot)
        #expect(editor.mediaPanelToast != nil && !editor.productionStarting)
        #expect(editor.declaredProductionContract == nil && editor.canChangeFormat)
        #expect(ProjectPluginSettings.productionContractResolution(projectURL: working) == .absent)
        #expect(DataRootResolver.dataRoot(of: working) == nil)
    }

    @Test @MainActor func startWaitsForARunningExport() async throws {
        let home = try plainPackage()
        let output = home.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".ngv")
        defer { try? FileManager.default.removeItem(at: home); try? FileManager.default.removeItem(at: output) }
        let editor = startupEditor()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy() }
        await ExportCoordinator.acquireExport()
        var gateHeld = true
        defer { if gateHeld { ExportCoordinator.endExport() } }
        let job = try await ExportQueue.shared.enqueueProjectPackage(editor: editor, outputURL: output)
        #expect(!job.status.isTerminal)
        editor.startProduction()
        await editor.waitForProductionStartup()
        #expect(editor.mediaPanelToast?.message.contains("Finish the current export first") == true)
        #expect(!editor.productionStarting && !editor.hasProductionPipeline)
        let working = try #require(editor.workingRoot)
        #expect(!FileManager.default.fileExists(atPath: working.appendingPathComponent(DataRootResolver.pipelineDirname).path))
        ExportCoordinator.endExport()
        gateHeld = false
        #expect(await ExportQueue.shared.waitForCompletion(jobID: job.id)?.status == .completed)
        editor.startProduction()
        await editor.waitForProductionStartup()
        #expect(editor.hasProductionPipeline)
    }

    @MainActor private func startupAgent() -> AgentService {
        AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeReadinessOverride: { .upstream("The startup unit fixture does not launch an agent runtime.") })
    }

    @MainActor private func startupEditor() -> EditorViewModel {
        EditorViewModel(agentService: startupAgent())
    }

    private func plainPackage(exportedBefore: Bool = false) throws -> URL {
        let home = try Fixtures.prepareProjectPackage(at: FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".ngv"))
        if exportedBefore {
            let delivery = home.appendingPathComponent("pipeline/delivery")
            try FileManager.default.createDirectory(at: delivery, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: delivery.appendingPathComponent("job.json"))
        }
        return home
    }
}
