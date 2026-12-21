import AppKit
import Foundation
import NexGenEngine

@MainActor
enum NativeNewMusicvideoAcceptance {
    static func create(service: AgentService, binding: ProjectPackBinding, output: URL,
                       resolution: QualityPreset? = nil) async throws -> (VideoProject, URL) {
        guard WorkspaceUIAcceptance.isRequested, let packPath = ProcessInfo.processInfo.environment["NGV_WORKSPACE_UI_PACK"],
              let info = PluginBundleInfo(bundleURL: URL(fileURLWithPath: packPath)),
              info.id == binding.id, info.version == binding.version, info.projectSchema == binding.projectSchema,
              PluginGate.evaluate(info: info, appVersion: AppVersion.marketing) == nil,
              PluginSignature.verify(bundleURL: URL(fileURLWithPath: packPath), host: PluginSignature.hostSigningState()) == nil,
              PluginLoader.runtimeRejection(id: binding.id, version: binding.version) == nil else {
            throw GateBlocked("Native New Music Video requires the actual verified same-source CI pack.")
        }
        let packURL = URL(fileURLWithPath: packPath)
        guard PluginCatalogService.nativeAcceptanceSession == nil, AppState.shared.newProjectDocumentFactory == nil,
              let resident = PluginLoader.residentRecordsForInventory().first(where: { $0.id == binding.id && $0.version == binding.version && $0.isLoaded }),
              resident.bundleURL.resolvingSymlinksInPath() == packURL.resolvingSymlinksInPath() else {
            throw GateBlocked("Native creation requires its own verified resident CI pack and no other active creation fixture.")
        }
        let zip = output.appendingPathComponent("native-new-musicvideo-pack.zip")
        let archiveTask = Task.detached {
            guard !FileManager.default.fileExists(atPath: zip.path) else { throw GateBlocked("Use a fresh native pack evidence directory.") }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-c", "-k", "--keepParent", packURL.path, zip.path]
            process.standardInput = FileHandle.nullDevice
            let log = output.appendingPathComponent("native-new-pack-archive.log")
            guard FileManager.default.createFile(atPath: log.path, contents: nil) else { throw GateBlocked("The pack archive log could not be created.") }
            let handle = try FileHandle(forWritingTo: log)
            defer { try? handle.close() }
            process.standardOutput = handle
            process.standardError = handle
            try process.runCoordinated()
            defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
            let deadline = Date().addingTimeInterval(30)
            while process.isRunning {
                try Task.checkCancellation()
                guard Date() < deadline else { throw GateBlocked("Archiving the actual CI pack timed out.") }
                try await Task.sleep(for: .milliseconds(50))
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw GateBlocked("The actual CI pack could not be archived.") }
            return try Data(contentsOf: zip)
        }
        let zipBytes = try await withTaskCancellationHandler { try await archiveTask.value } onCancel: { archiveTask.cancel() }
        let zipURL = URL(string: "https://native-new-musicvideo.invalid/musicvideo.ngvpack.zip")!
        let entry = PluginCatalog.Entry(id: info.id, displayName: info.displayName, tagline: info.tagline,
            version: info.version, projectSchema: info.projectSchema, migratesFrom: info.migratesFrom,
            minAppVersion: info.minAppVersion, url: zipURL, sha256: FileDigest.sha256(of: zipBytes))
        let catalogBytes = try JSONSerialization.data(withJSONObject: ["plugins": [["id": entry.id,
            "displayName": entry.displayName, "tagline": entry.tagline, "version": entry.version,
            "projectSchema": entry.projectSchema, "migratesFrom": entry.migratesFrom,
            "minAppVersion": entry.minAppVersion, "url": zipURL.absoluteString, "sha256": entry.sha256]]], options: [.sortedKeys])
        try catalogBytes.write(to: output.appendingPathComponent("native-new-project-catalog.json"), options: .atomic)
        let previousSession = PluginCatalogService.nativeAcceptanceSession
        let previousFactory = AppState.shared.newProjectDocumentFactory
        guard previousSession == nil, previousFactory == nil else { throw GateBlocked("Another native creation fixture is active.") }
        let catalogURL = PluginCatalogService.catalogURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativeNewMusicvideoHTTP.self]
        configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration)
        PluginCatalogService.nativeAcceptanceSession = session
        defer {
            PluginCatalogService.nativeAcceptanceSession = previousSession
            AppState.shared.newProjectDocumentFactory = previousFactory
            session.invalidateAndCancel(); NativeNewMusicvideoHTTP.clear()
        }
        NativeNewMusicvideoHTTP.install(catalogURL: catalogURL, catalog: catalogBytes, zipURL: zipURL, zip: zipBytes)
        let freshInstallation = PluginPaths.installedBundle(id: binding.id, version: binding.version) == nil
        guard freshInstallation else {
            throw GateBlocked("Native New Music Video requires a fresh isolated pack installation.")
        }
        let prior = output.resolvingSymlinksInPath().appendingPathComponent("Previous Music Video.ngv", isDirectory: true)
        try FileManager.default.createDirectory(at: prior, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: prior) }
        guard let source = ProjectPackBinding(id: "musicvideo", version: "0.5.8", projectSchema: "musicvideo/2.0.0") else {
            throw GateBlocked("The previous Music Video project binding is invalid.")
        }
        try ProjectPluginSettings.setActivePlugin(source, projectURL: prior)
        _ = try ProjectIdentity.regenerate(at: prior)
        let saved = try Data(contentsOf: prior.appendingPathComponent("ngv.json"))
        for expected in [["Install", "Update and Open"], ["Update and Open"]] {
            var actions: [String] = []
            let opened = await AppState.shared.ensurePackAvailable(for: prior) { _, _, action in
                actions.append(action)
                return action == "Install"
            }
            guard !opened, actions == expected, ProjectPackMigration.request(for: prior) == nil,
                  try Data(contentsOf: prior.appendingPathComponent("ngv.json")) == saved,
                  ProjectPackMigration.liveUpgradeOffer(source: source)?.target == binding else {
                throw GateBlocked("Opening a 0.5.8 project did not offer the verified catalog upgrade without changing its pin.")
            }
        }
        let installed = PluginLoader.installedInfo(id: binding.id, version: binding.version)
        let realInstallerAndSignature = installed.map { $0.info == info && PluginSignature.verify(bundleURL: $0.url, host: PluginSignature.hostSigningState()) == nil } == true
            && PluginLoader.liveBinding(id: binding.id) == binding
        guard realInstallerAndSignature else { throw GateBlocked("The real installer did not preserve the CI pack metadata/signature/live binding.") }
        var created: VideoProject?
        AppState.shared.newProjectDocumentFactory = {
            let document = VideoProject(agentService: service)
            created = document
            return document
        }
        HomeWindowController.shared.showWindow(nil)
        guard let home = HomeWindowController.shared.window else { throw GateBlocked("The actual Home window is unavailable.") }
        NSApp.mainMenu = MainMenuBuilder.buildMenu()
        home.setContentSize(NSSize(width: AppTheme.Window.projectMin.width, height: AppTheme.Window.homeMin.height))
        home.makeKeyAndOrderFront(nil); NSApp.activate()
        let driver = ProductionVisualSourcesDriver(window: home, output: output, name: "hostflow-new-project")
        let project = output.appendingPathComponent("Native Music Video.ngv", isDirectory: true)
        var succeeded = false
        defer { if !succeeded { created?.close() } }
        do {
            try await driver.wait("native Home window is ready for input") {
                NSApp.isActive && NSApp.keyWindow === home && home.isVisible && home.isKeyWindow && home.occlusionState.contains(.visible)
            }
            if ChangelogStore.shared.pending != nil {
                try AppNativeMenuAcceptance.accessibilityClick("Continue", in: home, driver: driver)
                try await driver.wait("actual release notes dismissed") { ChangelogStore.shared.pending == nil }
            }
            try await driver.wait("New Project is on the front Home window") {
                guard let root = home.contentView, let frame = WorkspaceUIAcceptance.probeFrame(identifier: "home.new", in: home) else { return false }
                let center = root.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
                return home.isKeyWindow && NSWindow.windowNumber(at: home.convertPoint(toScreen: center),
                    belowWindowWithWindowNumber: 0) == home.windowNumber
            }
            try await driver.waitForPresentation(of: home, control: "home.new")
            try await driver.click("home.new", in: home)
            let format = try await driver.sheet("home.format.musicvideo", parent: home, waitForControl: true)
            try await driver.reveal("home.format.musicvideo", in: format)
            try await driver.click("home.format.musicvideo", in: format)
            try await driver.wait("native Music Video format selected") {
                driver.text("home.format.musicvideo", in: format) == "selected"
                    && driver.text("home.format.generic", in: format) == "unselected"
            }
            try driver.visible(["home.format.musicvideo", "home.format.cancel", "home.format.create"], in: format)
            try driver.capture("native-musicvideo-format", target: format)
            try await driver.click("home.format.create", in: format)
            try await driver.saveFile(project, in: home, returnsToParent: false)
            try await driver.wait("actual native Music Video document opened", seconds: 30) {
                guard let document = created else { return false }
                return AppState.shared.activeProject === document && document.fileURL?.standardizedFileURL == project.standardizedFileURL
                    && document.windowControllers.contains { $0.window?.isVisible == true && $0.window?.isKeyWindow == true }
            }
            let pipelineAbsentBeforeStart = created.map { $0.editorViewModel.declaredProductionContract == nil && !$0.editorViewModel.hasProductionPipeline } == true
            guard let document = created, let window = document.windowControllers.first?.window,
                  document.editorViewModel.declaredPluginBinding == binding,
                  document.editorViewModel.agentService === service,
                  pipelineAbsentBeforeStart,
                  let identity = ProjectIdentity.existingUUID(for: project) else {
                throw GateBlocked("Native New did not create its own exact Music Video document before production.")
            }
            let settings = try Data(contentsOf: project.appendingPathComponent("ngv.json"))
            try settings.write(to: output.appendingPathComponent("native-new-project-ngv.json"), options: .atomic)
            window.setContentSize(AppTheme.Window.projectMin)
            try await driver.waitForPresentation(of: window, control: "editor.workspace.production")
            try await driver.click("editor.workspace.production", in: window, enabled: false)
            try await driver.reveal(PipelinePanelView.startProductionProbeID, in: window)
            try driver.capture("native-musicvideo-before-start", target: window)
            if let resolution {
                let editor = document.editorViewModel
                try await driver.click("project.settings.open", in: window)
                try await driver.menu("project.settings.Resolution", title: resolution.label, in: window)
                try await driver.wait("start screen resolution set to \(resolution.label)") {
                    resolution.matches(width: editor.timeline.width, height: editor.timeline.height)
                }
                try driver.capture("native-musicvideo-start-resolution", target: window)
                try await driver.reveal("project.settings.startProduction", in: window)
                try await driver.click("project.settings.startProduction", in: window)
            } else {
                try await driver.click(PipelinePanelView.startProductionProbeID, in: window)
            }
            try await driver.wait("native production setup reached Track", seconds: 60) {
                document.editorViewModel.hasProductionPipeline && service.pendingDialog?.title == "Track"
                    && !document.editorViewModel.productionStarting
            }
            guard let startedHome = document.editorViewModel.workingRoot,
                  ProjectIdentity.existingUUID(for: startedHome) == identity else { throw GateBlocked("Starting Music Video changed its actual project identity.") }
            let startedSettings = try Data(contentsOf: startedHome.appendingPathComponent("ngv.json"))
            try startedSettings.write(to: output.appendingPathComponent("native-new-project-started-ngv.json"), options: .atomic)
            let freshCatalogGate = freshInstallation && NativeNewMusicvideoHTTP.catalogRequests >= 1 && NativeNewMusicvideoHTTP.zipRequests == 1
                && NativeNewMusicvideoHTTP.unexpectedRequests.isEmpty
            guard freshCatalogGate else { throw GateBlocked("Native creation did not fetch the current catalog or used an unexpected transport.") }
            try driver.record("native New Music Video completed", fields: ["projectID": identity, "binding": ["id": binding.id,
                "version": binding.version, "projectSchema": binding.projectSchema], "catalogSHA256": FileDigest.sha256(of: catalogBytes),
                "zipSHA256": FileDigest.sha256(of: zipBytes), "settingsSHA256": FileDigest.sha256(of: settings),
                "startedSettingsSHA256": FileDigest.sha256(of: startedSettings), "activation": "already-loaded-same-CI-pack",
                "unexpectedRequests": NativeNewMusicvideoHTTP.unexpectedRequests,
                "catalogRequests": NativeNewMusicvideoHTTP.catalogRequests, "zipRequests": NativeNewMusicvideoHTTP.zipRequests,
                "freshCatalogGate": freshCatalogGate, "realInstallerAndSignature": realInstallerAndSignature, "pipelineAbsentBeforeStart": pipelineAbsentBeforeStart,
                "nextIntake": "Track", "viewport": try ProductionV2OwnerAcceptance.actualViewport(window),
                "liveCatalog": false, "runtimeFixture": true])
            try JSONSerialization.data(withJSONObject: driver.result(), options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("hostflow-new-project-result.json"), options: .atomic)
            succeeded = true
            return (document, project)
        } catch { driver.failure(error); throw error }
    }
}
