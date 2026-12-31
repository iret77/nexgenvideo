import AppKit
import NexGenEngine

@MainActor
enum MediaRelinkAcceptance {
    static func run(savedProject: URL, sources: URL, output: URL, scale: Double) async throws -> [String: Any] {
        let name = "media-relink-\(Int(scale * 100))"
        let package = output.appendingPathComponent(name + ".ngv", isDirectory: true)
        let originalManifest = try Data(contentsOf: savedProject.appendingPathComponent(Project.manifestFilename))
        let originalTimeline = try Data(contentsOf: savedProject.appendingPathComponent(Project.timelineFilename))
        try FileManager.default.copyItem(at: savedProject, to: package)
        let identity = try ProjectIdentity.regenerate(at: package)
        let manifestURL = package.appendingPathComponent(Project.manifestFilename)
        var manifest = try JSONDecoder().decode(MediaManifest.self, from: originalManifest)
        let names: Set<String> = ["Original.mov", "Ambience.wav", "Reference.png"]
        var ids: [String: String] = [:]
        for index in manifest.entries.indices {
            guard let filename = manifest.entries[index].originalFilename, names.contains(filename) else { continue }
            let missing = output.appendingPathComponent(name + "-offline").appendingPathComponent(filename)
            guard !FileManager.default.fileExists(atPath: missing.path) else { throw GateBlocked("The offline media fixture already exists.") }
            manifest.entries[index].source = .external(absolutePath: missing.path)
            ids[filename] = manifest.entries[index].id
        }
        guard ids.count == 3, let videoID = ids["Original.mov"], let imageID = ids["Reference.png"] else {
            throw GateBlocked("Relink needs three real imported media sources.")
        }
        try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        let ambiguous = output.appendingPathComponent(name + "-ambiguous", isDirectory: true)
        for directory in ["One", "Two"] {
            let location = ambiguous.appendingPathComponent(directory, isDirectory: true)
            try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: sources.appendingPathComponent("Original.mov"), to: location.appendingPathComponent("Original.mov"))
        }
        let document = try await VideoProject.load(from: package, agentService: AgentService(refreshBackendStatusOnInit: false))
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        guard let window = document.windowControllers.first?.window else { throw GateBlocked("The offline library window did not open.") }
        document.showWindows()
        NSApp.mainMenu = MainMenuBuilder.buildMenu()
        window.setContentSize(NSSize(width: 960, height: 640))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let editor = document.editorViewModel
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: name)
        var closed = false
        defer { if !closed { document.close() } }
        func select(_ id: String) async throws {
            try await driver.click("media.asset." + id, in: window)
            try await driver.wait("visible offline source " + id) {
                editor.selectedMediaAssetIds == [id] && driver.state("preview.relink.file." + id, in: window) == true
            }
        }
        @MainActor final class Refusal { var captured = false; var failure: (any Error)? }
        // The message leaves after four seconds, before the external dialog test reports back, so it is watched from the start.
        func refused(_ source: URL, trigger: String, message: String, label: String, stage: String) async throws -> Bool {
            let refusal = Refusal()
            let shown: @MainActor () -> Bool = { driver.text("media.toast", in: window)?.contains(message) == true }
            guard !shown() else { throw GateBlocked("The refusal was already visible: " + message) }
            let watch = Task { @MainActor in
                do {
                    while !shown() { try await Task.sleep(for: .milliseconds(50)) }
                    // Let the banner finish appearing.
                    try await Task.sleep(for: .milliseconds(500))
                    guard shown() else { throw GateBlocked("The refusal vanished at once: " + message) }
                    try driver.capture(label, target: window)
                    refusal.captured = true
                } catch { refusal.failure = error }
            }
            defer { watch.cancel() }
            try await driver.chooseFile(source, in: window, trigger: trigger)
            try await driver.wait(stage) { refusal.captured || refusal.failure != nil }
            if let failure = refusal.failure { throw failure }
            return refusal.captured
        }
        do {
            try await driver.click("editor.workspace.edit", in: window, enabled: false)
            try await driver.wait("offline edit workspace") { editor.workspaceFocus == .edit }
            try await driver.menu("media.menu.View", title: MediaBrowserViewMode.flat.title, in: window)
            try await driver.wait("three offline original sources") { ids.values.allSatisfy { editor.isMediaOffline($0) } }
            let timeline = editor.timeline
            try await select(videoID)
            try driver.capture("offline-source", target: window)
            try await driver.chooseFile(nil, in: window, trigger: "preview.relink.file." + videoID)
            let cancelPreserved = editor.mediaManifest == manifest && editor.timeline == timeline && editor.isMediaOffline(videoID)
            guard cancelPreserved else { throw GateBlocked("Cancelled Relink changed the project.") }
            let incompatibleShown = try await refused(sources.appendingPathComponent("Brief.txt"), trigger: "preview.relink.file." + videoID,
                message: "Choose a supported video file", label: "incompatible-source", stage: "visible incompatible source refusal")
            let incompatibleRejected = incompatibleShown && editor.mediaManifest == manifest
            guard incompatibleRejected else { throw GateBlocked("Relink accepted a document for a video.") }
            let ambiguousShown = try await refused(ambiguous, trigger: "preview.relink.folder",
                message: "Multiple files match Original.mov", label: "ambiguous-folder", stage: "visible ambiguous filename refusal")
            let ambiguousRejected = ambiguousShown && editor.mediaManifest == manifest && editor.timeline == timeline
            guard ambiguousRejected else {
                throw GateBlocked("Folder Relink silently chose one of several same-named sources.")
            }
            try await driver.chooseFile(sources.appendingPathComponent("Original.mov"), in: window, trigger: "preview.relink.file." + videoID)
            try await driver.wait("native single-file relink") {
                !editor.isMediaOffline(videoID) && editor.mediaAssets.first(where: { $0.id == videoID })?.userFacingFilename == "Original.mov"
            }
            let fileRelinked = !editor.isMediaOffline(videoID)
            try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
            try await driver.wait("native relink undo") { editor.mediaManifest == manifest && editor.isMediaOffline(videoID) }
            let relinkUndone = editor.mediaManifest == manifest && editor.isMediaOffline(videoID)
            try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
            try await driver.wait("native relink redo") { !editor.isMediaOffline(videoID) }
            let relinkRedone = !editor.isMediaOffline(videoID)
            try await select(imageID)
            try await driver.chooseFile(sources, in: window, trigger: "preview.relink.folder")
            try await driver.wait("native unique folder relink") { ids.values.allSatisfy { !editor.isMediaOffline($0) } }
            let folderRelinked = ids.values.allSatisfy { !editor.isMediaOffline($0) }
            let identitiesPreserved = editor.timeline == timeline && Set(editor.mediaAssets.map(\.id)) == Set(manifest.entries.map(\.id))
            guard identitiesPreserved, let home = editor.workingRoot else { throw GateBlocked("Relink replaced an asset or a timeline clip instance.") }
            var relinkedSources: [String: String] = [:], chosenSources: [String: String] = [:]
            for (filename, id) in ids {
                guard let asset = editor.mediaAssets.first(where: { $0.id == id }),
                      asset.url.path.hasPrefix(home.path + "/media/"),
                      asset.userFacingFilename == filename else {
                    throw GateBlocked("Relink did not preserve the exact chosen source: " + filename)
                }
                relinkedSources[filename] = try FileDigest.sha256(of: asset.url)
                chosenSources[filename] = try FileDigest.sha256(of: sources.appendingPathComponent(filename))
                guard relinkedSources[filename] == chosenSources[filename] else {
                    throw GateBlocked("Relink did not preserve the exact chosen source: " + filename)
                }
            }
            try driver.capture("all-relinked", target: window)
            let recovered = editor.mediaManifest
            guard document.isDocumentEdited else { throw GateBlocked("Relink did not mark the project unsaved.") }
            try driver.pressKey(1, characters: "s", modifiers: .command, in: window)
            var savedManifest: MediaManifest?
            try await driver.wait("save relinked sources", seconds: 30) {
                guard !document.isDocumentEdited, let data = try? Data(contentsOf: manifestURL),
                      let saved = try? JSONDecoder().decode(MediaManifest.self, from: data) else { return false }
                savedManifest = saved
                return saved == recovered
            }
            document.close(); closed = true
            let reopened = try await VideoProject.load(from: package, agentService: AgentService(refreshBackendStatusOnInit: false))
            NSDocumentController.shared.addDocument(reopened)
            reopened.makeWindowControllers()
            defer { reopened.close() }
            guard let reopenedHome = reopened.editorViewModel.workingRoot else { throw GateBlocked("The relinked project did not reopen.") }
            let reopenedExact = savedManifest == recovered && reopened.editorViewModel.mediaManifest == recovered
                && reopened.editorViewModel.timeline == timeline && ProjectIdentity.existingUUID(for: reopenedHome) == identity
            let originalPreserved = try Data(contentsOf: savedProject.appendingPathComponent(Project.manifestFilename)) == originalManifest
                && Data(contentsOf: savedProject.appendingPathComponent(Project.timelineFilename)) == originalTimeline
            guard reopenedExact, originalPreserved else {
                throw GateBlocked("Relink did not survive reopen or changed the original project.")
            }
            var reopenedSources: [String: String] = [:]
            for (filename, id) in ids {
                guard let url = reopened.editorViewModel.mediaResolver.resolveURL(for: id) else {
                    throw GateBlocked("Relinked source bytes did not survive Save and reopen.")
                }
                reopenedSources[filename] = try FileDigest.sha256(of: url)
            }
            guard reopenedSources == chosenSources else { throw GateBlocked("Relinked source bytes did not survive Save and reopen.") }
            let claims: [String: Bool] = ["cancelPreservedBindings": cancelPreserved, "incompatibleSourceRejected": incompatibleRejected,
                "ambiguousFolderRejected": ambiguousRejected, "nativeFileUndoRedo": fileRelinked && relinkUndone && relinkRedone,
                "nativeFolderRelink": folderRelinked, "identitiesAndTimelinePreserved": identitiesPreserved,
                "exactSourceBytes": chosenSources.count == ids.count && relinkedSources == chosenSources,
                "nativeSaveAndReopen": reopenedExact && reopenedSources == chosenSources, "originalProjectPreserved": originalPreserved]
            var result = driver.result()
            for (key, value) in claims { result[key] = value }
            return result
        } catch { driver.failure(error); throw error }
    }
}
