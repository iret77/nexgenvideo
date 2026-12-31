import Foundation
import Testing
import NexGenEngine
import MusicvideoPlugin

@testable import NexGenVideo

@MainActor
@Suite("ProjectWorkingCopy")
struct ProjectWorkingCopyTests {
    private func tempPackage(
        pipelineName: String? = DataRootResolver.pipelineDirname
    ) throws -> URL {
        let pkg = FileManager.default.temporaryDirectory
            .appendingPathComponent("ngv-wc-\(UUID().uuidString).ngv", isDirectory: true)
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try JSONEncoder().encode(Timeline()).write(
            to: pkg.appendingPathComponent(Project.timelineFilename)
        )
        try JSONEncoder().encode(MediaManifest()).write(
            to: pkg.appendingPathComponent(Project.manifestFilename)
        )
        try JSONEncoder().encode(GenerationLog()).write(
            to: pkg.appendingPathComponent(Project.generationLogFilename)
        )
        let media = pkg.appendingPathComponent(Project.mediaDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data("saved-media".utf8).write(to: media.appendingPathComponent("saved.mov"))
        let chat = pkg.appendingPathComponent(ChatSessionStore.dirName, isDirectory: true)
        try FileManager.default.createDirectory(at: chat, withIntermediateDirectories: true)
        try Data("{\"saved\":true}".utf8).write(to: chat.appendingPathComponent("saved.json"))
        if let pipelineName {
            let pipeline = pkg.appendingPathComponent(pipelineName, isDirectory: true)
            try FileManager.default.createDirectory(
                at: pipeline,
                withIntermediateDirectories: true
            )
            try "project: demo\nmode: beat\n".write(
                to: pipeline.appendingPathComponent("project.yaml"),
                atomically: true,
                encoding: .utf8
            )
            try "hello".write(
                to: pipeline.appendingPathComponent("bible.yaml"),
                atomically: true,
                encoding: .utf8
            )
        }
        try ProjectPluginSettings.setActivePlugin(CurrentMusicvideoFixture.binding, projectURL: pkg)
        _ = try ProjectIdentity.uuid(for: pkg)
        return pkg
    }

    private func uniqueKey() -> String { "test-\(UUID().uuidString)" }

    private func musicvideoBinding(
        version: String? = nil,
        schema: String = "musicvideo/2.0.0"
    ) throws -> ProjectPackBinding {
        try #require(ProjectPackBinding(
            id: "musicvideo",
            version: version ?? MusicvideoPack().version,
            projectSchema: schema
        ))
    }

    @Test("open with no working copy materializes from the package (no recovery)")
    func materializesFresh() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }

        let result = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        #expect(result.recoveredUnsaved == false)
        let copied = result.home.appendingPathComponent(DataRootResolver.pipelineDirname)
            .appendingPathComponent("bible.yaml")
        #expect(FileManager.default.fileExists(atPath: copied.path))
        #expect(FileManager.default.fileExists(
            atPath: result.home.appendingPathComponent(Project.timelineFilename).path
        ))
        #expect(FileManager.default.fileExists(
            atPath: result.home.appendingPathComponent(Project.mediaDirectoryName)
                .appendingPathComponent("saved.mov").path
        ))
        #expect(FileManager.default.fileExists(
            atPath: result.home.appendingPathComponent(ChatSessionStore.dirName)
                .appendingPathComponent("saved.json").path
        ))
    }

    @Test("a surviving working copy is reported as recovered unsaved work")
    func detectsCrashCopy() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }

        _ = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        try ProjectWorkingCopy.markDirty(key: key)
        let second = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        #expect(second.recoveredUnsaved == true)
    }

    @Test("a project with production data from an early version is refused and stays unchanged",
          arguments: [DataRootResolver.pipelineDirname, "_studio", ""])
    func refusesEarlyProductionData(directory: String) async throws {
        let pkg = try tempPackage(pipelineName: directory)
        try ProjectPluginSettings.setActivePlugin(nil, projectURL: pkg)
        let key = try ProjectIdentity.key(for: pkg)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let saved = try fileContents(of: pkg)
        do {
            _ = try await VideoProject.load(from: pkg)
            Issue.record("A project with early production data was opened")
        } catch {
            #expect(error.localizedDescription
                == "This project can't be opened because its production was made with an early version of NexGenVideo.")
        }
        #expect(try fileContents(of: pkg) == saved)
        #expect(!FileManager.default.fileExists(atPath: ProjectWorkingCopy.home(key).path))
    }

    @Test("a project that names a format pack without its exact version is refused and stays unchanged")
    func refusesPartialPackBinding() async throws {
        let pkg = try tempPackage()
        defer { try? FileManager.default.removeItem(at: pkg) }
        try Data(#"{"activePlugin":"musicvideo"}"#.utf8).write(to: pkg.appendingPathComponent(ProjectPluginSettings.filename))
        let saved = try fileContents(of: pkg)
        await #expect(throws: ProjectFormatSettingsUnavailableError.self) { _ = try await VideoProject.load(from: pkg) }
        #expect(try fileContents(of: pkg) == saved)
    }

    @Test("a Recovery copy with production data from an early version is refused and both copies stay unchanged")
    func refusesEarlyProductionRecovery() throws {
        let pkg = try tempPackage(pipelineName: nil)
        try ProjectPluginSettings.setActivePlugin(nil, projectURL: pkg)
        let key = try ProjectIdentity.key(for: pkg)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let opened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        let pipeline = opened.home.appendingPathComponent(DataRootResolver.pipelineDirname)
        try FileManager.default.createDirectory(at: pipeline, withIntermediateDirectories: true)
        try Data("project: demo\nmode: beat\n".utf8).write(to: pipeline.appendingPathComponent("project.yaml"))
        try ProjectWorkingCopy.markDirty(key: key)
        let saved = try fileContents(of: pkg), unsaved = try fileContents(of: opened.home)
        #expect(throws: UnsupportedProductionError.self) {
            try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        }
        #expect(try fileContents(of: pkg) == saved)
        #expect(try fileContents(of: opened.home) == unsaved)
    }

    private func fileContents(of root: URL) throws -> [String: Data] {
        var contents: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            let url = root.appendingPathComponent(path)
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                contents[path] = try Data(contentsOf: url)
            }
        }
        return contents
    }

    @Test("matching Core contracts recover later unsaved production work")
    func recoversMatchingCoreContract() throws {
        let pkg = try tempPackage()
        try ProjectPluginSettings.setActivePlugin(nil, projectURL: pkg)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: pkg)
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let opened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        let pending = opened.home.appendingPathComponent("pipeline/unapproved-draft.txt")
        try Data("Unsaved work".utf8).write(to: pending)
        try ProjectWorkingCopy.markDirty(key: key)
        let recovered = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        #expect(recovered.recoveredUnsaved)
        #expect(try Data(contentsOf: pending) == Data("Unsaved work".utf8))
    }

    @Test("markers survive recovery, save, and package reopen")
    func markerRecoveryAndSaveRoundTrip() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        _ = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        let marker = TimelineMarker(
            id: "persistent-marker",
            startFrame: 72,
            durationFrames: 24,
            title: "Review shot",
            note: "Confirm continuity.",
            type: .shot,
            color: TextStyle.RGBA(r: 0.1, g: 0.5, b: 0.8, a: 1)
        )
        let timeline = Timeline(fps: 24, markers: [marker])
        try ProjectWorkingCopy.checkpoint(key: key, snapshot: .init(
            timeline: JSONEncoder().encode(timeline),
            manifest: nil,
            generationLog: nil,
            thumbnail: nil,
            chatSessionFiles: []
        ))

        let recovered = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        #expect(recovered.recoveredUnsaved)
        let recoveryTimeline = try JSONDecoder().decode(
            Timeline.self,
            from: Data(contentsOf: recovered.home.appendingPathComponent(Project.timelineFilename))
        )
        #expect(recoveryTimeline.markers == [marker])

        try ProjectWorkingCopy.persist(key: key, to: pkg)
        let savedTimeline = try JSONDecoder().decode(
            Timeline.self,
            from: Data(contentsOf: pkg.appendingPathComponent(Project.timelineFilename))
        )
        #expect(savedTimeline.markers == [marker])

        ProjectWorkingCopy.discard(key: key)
        let reopened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        #expect(reopened.recoveredUnsaved == false)
        let reopenedTimeline = try JSONDecoder().decode(
            Timeline.self,
            from: Data(contentsOf: reopened.home.appendingPathComponent(Project.timelineFilename))
        )
        #expect(reopenedTimeline.markers == [marker])
    }

    @Test("a working copy missing the completion sentinel is rebuilt, not recovered")
    func partialCopyNotRecovered() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }

        let home = try ProjectWorkingCopy.materialize(key: key, packageURL: pkg)
        // Simulate a partial/old copy: valid project.yaml present, but no completion sentinel.
        try FileManager.default.removeItem(at: home.appendingPathComponent(".ngv-materialized"))
        let result = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        #expect(result.recoveredUnsaved == false)
    }

    @Test("persist syncs the working copy into the package")
    func persistRoundTrip() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }

        let home = try ProjectWorkingCopy.materialize(key: key, packageURL: pkg)
        // Edit the working copy, then persist.
        try "edited".write(
            to: home.appendingPathComponent(DataRootResolver.pipelineDirname).appendingPathComponent("bible.yaml"),
            atomically: true, encoding: .utf8)
        try ProjectWorkingCopy.persist(key: key, to: pkg)

        let persisted = pkg.appendingPathComponent(DataRootResolver.pipelineDirname)
            .appendingPathComponent("bible.yaml")
        #expect((try? String(contentsOf: persisted, encoding: .utf8)) == "edited")
    }

    @Test("materialize mirrors ngv.json so the pack + its analysis gate load in-session")
    func materializeMirrorsActivePackForRuntime() throws {
        try CurrentMusicvideoFixture.load()
        let pkg = try tempPackage()
        // The active pack lives in the PACKAGE's ngv.json (app metadata, sibling of pipeline/).
        try ProjectPluginSettings.setActivePlugin(CurrentMusicvideoFixture.binding, projectURL: pkg)
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }

        let home = try ProjectWorkingCopy.materialize(key: key, packageURL: pkg)

        // The runtime resolves the pack from the WORKING COPY (cockpit, gate enforcement, run_phase).
        // Before the mirror this returned nil → the pack silently never loaded in a session, disabling
        // the analysis DSP runner and its hard gate — letting the agent improvise the analysis.
        #expect(ProjectPluginSettings.activePlugin(projectURL: home) == "musicvideo")
        // …and the resolved pack actually wires the hard analysis gate that forces measured analysis.
        #expect(PackCatalog.registry(activePack: "musicvideo").gateRequirements["analysis"] != nil)
    }

    @Test("transaction commits the staged working copy but not the saved package")
    func transactionCommitsOnlyRecoveryCopy() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer {
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: pkg)
        }
        let home = try ProjectWorkingCopy.materialize(
            key: key,
            packageURL: pkg
        )
        let relative = "migration-proof.txt"

        try ProjectWorkingCopy.transact(key: key) { staging in
            try Data("migrated".utf8).write(
                to: staging.appendingPathComponent(relative)
            )
        }

        #expect(FileManager.default.fileExists(
            atPath: home.appendingPathComponent(relative).path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent(relative).path
        ))
    }

    @Test("failed transaction leaves the current working copy byte-for-byte intact")
    func transactionRollsBack() throws {
        enum Failure: Error { case expected }
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer {
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: pkg)
        }
        let home = try ProjectWorkingCopy.materialize(
            key: key,
            packageURL: pkg
        )
        let settings = home.appendingPathComponent(
            ProjectPluginSettings.filename
        )
        let before = try Data(contentsOf: settings)

        #expect(throws: Failure.self) {
            try ProjectWorkingCopy.transact(key: key) { staging in
                try Data("damaged".utf8).write(
                    to: staging.appendingPathComponent(
                        ProjectPluginSettings.filename
                    )
                )
                throw Failure.expected
            }
        }

        #expect(try Data(contentsOf: settings) == before)
    }

    @Test("project transaction publishes all staged files together")
    func projectTransactionPublishesTogether() throws {
        let pkg = try tempPackage()
        defer { try? FileManager.default.removeItem(at: pkg) }

        try ProjectWorkingCopy.transactProject(at: pkg) { staging in
            try Data("shotlist".utf8).write(
                to: staging.appendingPathComponent("shotlist-proof.txt")
            )
            try Data("lineage".utf8).write(
                to: staging.appendingPathComponent("lineage-proof.txt")
            )
        }

        #expect(FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent("shotlist-proof.txt").path
        ))
        #expect(FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent("lineage-proof.txt").path
        ))
    }

    @Test("failed project transaction leaves every current byte unchanged")
    func projectTransactionRollsBack() throws {
        enum Failure: Error { case expected }
        let pkg = try tempPackage()
        defer { try? FileManager.default.removeItem(at: pkg) }
        let settings = pkg.appendingPathComponent(ProjectPluginSettings.filename)
        let before = try Data(contentsOf: settings)

        #expect(throws: Failure.self) {
            try ProjectWorkingCopy.transactProject(at: pkg) { staging in
                try Data("damaged".utf8).write(
                    to: staging.appendingPathComponent(ProjectPluginSettings.filename)
                )
                try Data("partial".utf8).write(
                    to: staging.appendingPathComponent("shotlist-proof.txt")
                )
                throw Failure.expected
            }
        }

        #expect(try Data(contentsOf: settings) == before)
        #expect(!FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent("shotlist-proof.txt").path
        ))
    }

    @Test("project transaction rejects a live binding change before publish")
    func projectTransactionRechecksCurrentBinding() throws {
        try CurrentMusicvideoFixture.load()
        let pkg = try tempPackage()
        defer { try? FileManager.default.removeItem(at: pkg) }
        let trusted = try musicvideoBinding()
        let sibling = try musicvideoBinding(version: "0.4.5")
        try ProjectPluginSettings.setActivePlugin(trusted, projectURL: pkg)

        #expect(throws: GateBlocked.self) {
            try ProjectWorkingCopy.transactProject(
                at: pkg,
                validateCurrent: { current in
                    _ = try ProjectPackGate.requireMutation(
                        projectURL: current,
                        declaredPack: trusted.id,
                        declaredBinding: trusted,
                        declaredProductionContract: nil
                    )
                }
            ) { staging in
                try Data("staged".utf8).write(
                    to: staging.appendingPathComponent("shotlist-proof.txt")
                )
                try ProjectPluginSettings.setActivePlugin(
                    sibling,
                    projectURL: pkg
                )
            }
        }

        #expect(!FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent("shotlist-proof.txt").path
        ))
        #expect(ProjectPluginSettings.bindingResolution(projectURL: pkg) == .bound(sibling))
    }

    @Test("a pipeline transaction preserves concurrent files outside the pipeline")
    func pipelineTransactionPreservesProjectFiles() throws {
        let pkg = try tempPackage()
        defer { try? FileManager.default.removeItem(at: pkg) }
        let dataRoot = try #require(DataRootResolver.dataRoot(of: pkg))
        let mediaURL = pkg.appendingPathComponent("media/concurrent.mov")

        try ProjectWorkingCopy.transactPipeline(at: dataRoot) { stagingRoot in
            let stagedProjectHome = FrameInventory.projectHome(of: stagingRoot)
            #expect(
                try Data(contentsOf: stagedProjectHome.appendingPathComponent("media/saved.mov"))
                    == Data("saved-media".utf8)
            )
            try Data("phase-result".utf8).write(
                to: stagingRoot.appendingPathComponent("analysis.json")
            )
            try Data("provider-result".utf8).write(to: mediaURL)
        }

        #expect(try Data(contentsOf: mediaURL) == Data("provider-result".utf8))
        #expect(
            try Data(contentsOf: dataRoot.appendingPathComponent("analysis.json"))
                == Data("phase-result".utf8)
        )
    }

    @Test("a pipeline read-view clone rejects project symlinks")
    func pipelineTransactionRejectsSymlinks() throws {
        let pkg = try tempPackage()
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ngv-clone-outside-\(UUID().uuidString).txt"
        )
        defer {
            try? FileManager.default.removeItem(at: pkg)
            try? FileManager.default.removeItem(at: outside)
        }
        try Data("outside".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: pkg.appendingPathComponent("media/linked.mov"),
            withDestinationURL: outside
        )
        let dataRoot = try #require(DataRootResolver.dataRoot(of: pkg))

        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try ProjectWorkingCopy.transactPipeline(at: dataRoot) { stagingRoot in
                try Data("phase-result".utf8).write(
                    to: stagingRoot.appendingPathComponent("analysis.json")
                )
            }
        }

        #expect(try Data(contentsOf: outside) == Data("outside".utf8))
        #expect(!FileManager.default.fileExists(
            atPath: dataRoot.appendingPathComponent("analysis.json").path
        ))
    }

    @Test("working-copy transaction rejects a live binding change before publish")
    func workingCopyTransactionRechecksCurrentBinding() throws {
        try CurrentMusicvideoFixture.load()
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer {
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: pkg)
        }
        let trusted = try musicvideoBinding()
        let sibling = try musicvideoBinding(version: "0.4.5")
        try ProjectPluginSettings.setActivePlugin(trusted, projectURL: pkg)
        let opened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)

        #expect(throws: GateBlocked.self) {
            try ProjectWorkingCopy.transactChange(
                key: key,
                validateCurrent: { current in
                    _ = try ProjectPackGate.requireMutation(
                        projectURL: current,
                        declaredPack: trusted.id,
                        declaredBinding: trusted,
                        declaredProductionContract: nil
                    )
                }
            ) { staging in
                try Data("staged".utf8).write(
                    to: staging.appendingPathComponent("shotlist-proof.txt")
                )
                try ProjectPluginSettings.setActivePlugin(
                    sibling,
                    projectURL: opened.home
                )
                return true
            }
        }

        #expect(!FileManager.default.fileExists(
            atPath: opened.home.appendingPathComponent("shotlist-proof.txt").path
        ))
        #expect(ProjectPluginSettings.bindingResolution(projectURL: opened.home) == .bound(sibling))
    }

    @Test("package persist rechecks the source binding at the commit boundary")
    func persistRechecksSourceBinding() throws {
        try CurrentMusicvideoFixture.load()
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer {
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: pkg)
        }
        let trusted = try musicvideoBinding()
        let sibling = try musicvideoBinding(version: "0.4.5")
        try ProjectPluginSettings.setActivePlugin(trusted, projectURL: pkg)
        _ = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        let timelineURL = pkg.appendingPathComponent(Project.timelineFilename)
        let before = try Data(contentsOf: timelineURL)

        #expect(throws: GateBlocked.self) {
            try ProjectWorkingCopy.persist(
                key: key,
                to: pkg,
                validateSourceBeforeCommit: { current in
                    try ProjectPluginSettings.setActivePlugin(
                        sibling,
                        projectURL: current
                    )
                    _ = try ProjectPackGate.requireMutation(
                        projectURL: current,
                        declaredPack: trusted.id,
                        declaredBinding: trusted,
                        declaredProductionContract: nil
                    )
                }
            )
        }

        #expect(try Data(contentsOf: timelineURL) == before)
        #expect(ProjectPluginSettings.bindingResolution(projectURL: pkg) == .bound(trusted))
    }

    @Test("a recovered working copy with a different exact binding is not opened")
    func recoveredBindingRemainsUntrusted() throws {
        try CurrentMusicvideoFixture.load()
        let pkg = try tempPackage()
        let trusted = try musicvideoBinding()
        let sibling = try musicvideoBinding(version: "0.4.5")
        try ProjectPluginSettings.setActivePlugin(trusted, projectURL: pkg)
        let id = try #require(ProjectIdentity.existingUUID(for: pkg))
        let key = "p-\(id)"
        let first = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        try ProjectPluginSettings.setActivePlugin(
            sibling,
            projectURL: first.home
        )
        try ProjectWorkingCopy.markDirty(key: key)

        let editor = EditorViewModel()
        editor.projectURL = pkg
        defer {
            editor.releaseWorkingCopy()
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: pkg)
        }

        #expect(editor.workingRoot == nil)
        #expect(!editor.recoveredUnsavedWork)
        #expect(editor.declaredPluginBinding == trusted)
        #expect(
            ProjectPluginSettings.bindingResolution(projectURL: first.home)
                == .bound(sibling)
        )
        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            _ = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        }
    }

    @Test("an authorized upgraded recovery reopens and saves without rewriting the source early",
          arguments: ["musicvideo/2.0.0", "musicvideo/1.0.0"])
    func reopensPendingUpgrade(sourceSchema: String) throws {
        let pkg = try tempPackage(pipelineName: nil)
        let source = try musicvideoBinding(version: "0.5.0", schema: sourceSchema)
        let target = try musicvideoBinding(version: "0.5.1")
        try ProjectPluginSettings.setActivePlugin(source, projectURL: pkg)
        let key = try ProjectIdentity.key(for: pkg)
        let requestKey = "NGVPackMigration." + key
        defer {
            UserDefaults.standard.removeObject(forKey: requestKey)
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: pkg)
        }
        let savedSettings = try Data(contentsOf: pkg.appendingPathComponent("ngv.json"))
        let opened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        UserDefaults.standard.set(try JSONEncoder().encode(
            ProjectPackMigration.Request(source: source, target: target)
        ), forKey: requestKey)
        try ProjectWorkingCopy.transact(key: key) { staging in
            try ProjectPluginSettings.setActivePlugin(target, projectURL: staging)
            try Data("unsaved edit".utf8).write(to: staging.appendingPathComponent("edit.txt"))
        }
        for _ in 0..<2 {
            let resumed = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
            #expect(resumed.recoveredUnsaved)
            #expect(resumed.home == opened.home)
            #expect(ProjectPluginSettings.bindingResolution(projectURL: resumed.home) == .bound(target))
            #expect(try Data(contentsOf: pkg.appendingPathComponent("ngv.json")) == savedSettings)
            #expect(try String(contentsOf: resumed.home.appendingPathComponent("edit.txt"), encoding: .utf8) == "unsaved edit")
        }
        try ProjectWorkingCopy.persist(key: key, to: pkg)
        ProjectPackMigration.complete(projectURL: pkg)
        #expect(ProjectPluginSettings.bindingResolution(projectURL: pkg) == .bound(target))
        #expect(try ProjectWorkingCopy.open(key: key, packageURL: pkg).recoveredUnsaved)
    }

    @Test("a pending upgrade cannot authorize a changed source, target, identity or cancelled request",
          arguments: ["source", "target", "identity", "cancelled", "corrupt"])
    func rejectsUnrelatedUpgradeRecovery(change: String) throws {
        let pkg = try tempPackage(pipelineName: nil)
        let source = try musicvideoBinding(version: "0.5.0")
        let target = try musicvideoBinding(version: "0.5.1")
        let unrelated = try musicvideoBinding(version: "0.5.2")
        try ProjectPluginSettings.setActivePlugin(source, projectURL: pkg)
        let key = try ProjectIdentity.key(for: pkg)
        let requestKey = "NGVPackMigration." + key
        defer {
            UserDefaults.standard.removeObject(forKey: requestKey)
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: pkg)
        }
        let opened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        UserDefaults.standard.set(try JSONEncoder().encode(
            ProjectPackMigration.Request(source: source, target: target)
        ), forKey: requestKey)
        try ProjectWorkingCopy.transact(key: key) { staging in
            try ProjectPluginSettings.setActivePlugin(target, projectURL: staging)
        }
        switch change {
        case "source": try ProjectPluginSettings.setActivePlugin(unrelated, projectURL: pkg)
        case "target": try ProjectPluginSettings.setActivePlugin(unrelated, projectURL: opened.home)
        case "identity": try ProjectIdentity.regenerate(at: opened.home)
        case "corrupt": UserDefaults.standard.set(Data("invalid".utf8), forKey: requestKey)
        default: ProjectPackMigration.complete(projectURL: pkg)
        }
        let saved = try Data(contentsOf: pkg.appendingPathComponent("ngv.json"))
        let recovered = try Data(contentsOf: opened.home.appendingPathComponent("ngv.json"))
        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        }
        #expect(try Data(contentsOf: pkg.appendingPathComponent("ngv.json")) == saved)
        #expect(try Data(contentsOf: opened.home.appendingPathComponent("ngv.json")) == recovered)
    }

    @Test("a recovered upgrade into the Music Video production contract is refused and both copies stay unchanged")
    func refusesRecoveredUpgradeIntoProductionContract() throws {
        let pkg = try tempPackage(pipelineName: nil)
        try ProjectPluginSettings.setActivePlugin(try musicvideoBinding(version: "0.5.0"), projectURL: pkg)
        let target = try CurrentMusicvideoFixture.binding
        let key = try ProjectIdentity.key(for: pkg)
        defer {
            UserDefaults.standard.removeObject(forKey: ProjectPackMigration.keyPrefix + key)
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: pkg)
        }
        let opened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        UserDefaults.standard.set(try JSONEncoder().encode(
            ProjectPackMigration.Request(source: try musicvideoBinding(version: "0.5.0"), target: target)
        ), forKey: ProjectPackMigration.keyPrefix + key)
        try ProjectWorkingCopy.transact(key: key) { staging in
            try ProjectPluginSettings.setActivePlugin(target, projectURL: staging)
        }
        let saved = try fileContents(of: pkg), unsaved = try fileContents(of: opened.home)
        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        }
        #expect(try fileContents(of: pkg) == saved)
        #expect(try fileContents(of: opened.home) == unsaved)
    }

    private struct UpgradedPack: Pack {
        let name: String
        let version = "1.1.0"
        var manifest: PackManifest { .init(id: name, displayName: "Upgrade fixture", tagline: "", accentHex: "#3366CC") }
        var starters: [PackStarter] { [] }
        func register(_ registry: EngineRegistry) {
            let id = name
            registry.registerWiringProbe { PackWiring.token(pack: id, nonce: $0) }
        }
    }

    @Test("an upgraded editor trusts the authorized target without trusting later recovery edits")
    func upgradedEditorUsesAuthorizedTarget() throws {
        let pkg = try tempPackage(pipelineName: nil)
        let pack = UpgradedPack(name: "upgrade-" + UUID().uuidString.lowercased())
        PackCatalog.register(pack)
        PhaseContractStore.register(.init(packID: pack.name, packVersion: pack.version, engineContract: EngineContract.current,
            projectSchema: pack.name + "/1.0.0", manifest: .init(contractID: "upgrade.pipeline.v1", packID: pack.name,
                resourceRoot: "Upgrade", hardStepsManifestID: "hardsteps/1.0", display: .init(title: "Upgrade"), phases: []),
            hardSteps: .empty, resourceRoot: pkg, phases: []))
        defer {
            PhaseContractStore.remove(packID: pack.name)
            PackCatalog.remove(named: pack.name)
        }
        func binding(_ version: String) throws -> ProjectPackBinding {
            try #require(ProjectPackBinding(id: pack.name, version: version, projectSchema: pack.name + "/1.0.0"))
        }
        let source = try binding("1.0.0")
        let target = try binding(pack.version)
        let unrelated = try binding("1.2.0")
        try ProjectPluginSettings.setActivePlugin(source, projectURL: pkg)
        let key = try ProjectIdentity.key(for: pkg)
        let editor = EditorViewModel()
        defer {
            editor.releaseWorkingCopy()
            ProjectPackMigration.complete(projectURL: pkg)
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: pkg)
        }
        _ = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        UserDefaults.standard.set(try JSONEncoder().encode(
            ProjectPackMigration.Request(source: source, target: target)
        ), forKey: ProjectPackMigration.keyPrefix + key)
        try ProjectWorkingCopy.transact(key: key) { staging in
            try ProjectPluginSettings.setActivePlugin(target, projectURL: staging)
        }
        let reopened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        editor.adoptWorkingCopy(reopened, key: key, packageURL: pkg)
        #expect(editor.declaredPluginBinding == target)
        let expectedPalette = ProjectPalette.resolve(hex: pack.manifest.accentHex)
        #expect(expectedPalette != .neutral)
        #expect(editor.projectPalette == expectedPalette)
        #expect(editor.activePackAccentColor == expectedPalette.accent)
        #expect(ProjectPluginSettings.bindingResolution(projectURL: pkg) == .bound(source))
        #expect(try ProjectPackGate.requireLiveMutation(
            projectURL: reopened.home,
            declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract
        ) == target.id)
        try ProjectPluginSettings.setActivePlugin(unrelated, projectURL: reopened.home)
        #expect(editor.declaredPluginBinding == target)
        #expect(throws: (any Error).self) {
            try ProjectPackGate.requireLiveMutation(
                projectURL: reopened.home,
                declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding,
                declaredProductionContract: editor.declaredProductionContract
            )
        }
    }

    @Test("a format-pack upgrade rebinds only the Recovery copy and keeps every project file")
    func migrationRebindsOnlyTheRecoveryCopy() throws {
        let pkg = try tempPackage()
        // The upgrade transaction validates editable contents, so the kept chat must be a real session.
        let chatSession = ChatSession(title: "Saved chat", messages: [AgentMessage(role: .user, blocks: [.text("hi")])])
        try #require(ChatSessionStore.encodeSession(chatSession))
            .write(to: pkg.appendingPathComponent(ChatSessionStore.dirName).appendingPathComponent("saved.json"))
        let source = try musicvideoBinding(version: "0.5.0")
        let target = try musicvideoBinding(version: "0.5.1")
        try ProjectPluginSettings.setActivePlugin(source, projectURL: pkg)
        let key = try ProjectIdentity.key(for: pkg)
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let home = try ProjectWorkingCopy.open(key: key, packageURL: pkg).home
        let kept = ["media/saved.mov", ChatSessionStore.dirName + "/saved.json", Project.timelineFilename, "pipeline/bible.yaml"]
        let saved = try fileContents(of: pkg), before = try fileContents(of: home)

        try ProjectPackMigration.migrateWorkingCopy(key: key, target: target, migrate: { _ in })

        #expect(ProjectPluginSettings.bindingResolution(projectURL: home) == .bound(target))
        #expect(try fileContents(of: pkg) == saved)
        let after = try fileContents(of: home)
        for path in kept { #expect(after[path] != nil && after[path] == before[path]) }
    }

    @Test("a rejected Continue action reports failure in the agent instead of only the media tab")
    func starterFailureIsVisibleInAgent() throws {
        try CurrentMusicvideoFixture.load()
        let pkg = try tempPackage()
        let binding = try musicvideoBinding()
        try ProjectPluginSettings.setActivePlugin(binding, projectURL: pkg)
        let editor = EditorViewModel()
        editor.projectURL = pkg
        defer {
            editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: pkg)
        }
        let home = try #require(editor.workingRoot)
        try ProjectPluginSettings.setActivePlugin(
            musicvideoBinding(version: "0.9.9"), projectURL: home
        )
        editor.runActivePackStarter()
        #expect(editor.agentService.streamError != nil)
        #expect(editor.agentService.messages.isEmpty)
        #expect(!editor.agentService.isStreaming)
    }

    @Test("the package declaration stays independent from live working-copy verification")
    func packagePluginDeclarationIsIndependent() throws {
        try CurrentMusicvideoFixture.load()
        let pkg = try tempPackage()
        let editor = EditorViewModel()
        editor.projectURL = pkg
        defer {
            editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: pkg)
        }
        let home = try #require(editor.workingRoot)
        let dataRoot = try #require(
            DataRootResolver.dataRoot(of: home)
        )
        #expect(editor.activePluginName == "musicvideo")
        #expect(editor.declaredPluginName == "musicvideo")

        try ProjectPluginSettings.setActivePlugin(
            ProjectPackBinding(id: "other", version: "1.0.0", projectSchema: "other/1.0.0"),
            projectURL: home
        )

        #expect(editor.declaredPluginName == "musicvideo")
        #expect(throws: PhaseContractError.registryMismatch(
            "the project workflow differs from the trusted session declaration")) {
            try editor.pipelineAgentHarness.guardPhaseWork(
                phase: "project_init",
                dataRoot: dataRoot,
                declaredBinding: editor.declaredPluginBinding,
                declaredProductionContract: editor.declaredProductionContract
            )
        }
    }

    @Test("moving an open package preserves its live format declaration")
    func movingOpenPackagePreservesLiveDeclaration() throws {
        let pkg = try tempPackage(pipelineName: nil)
        let moved = pkg.deletingLastPathComponent().appendingPathComponent(
            "ngv-wc-moved-\(UUID().uuidString).ngv",
            isDirectory: true
        )
        let editor = EditorViewModel()
        editor.projectURL = pkg
        defer {
            editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: pkg)
            try? FileManager.default.removeItem(at: moved)
        }

        editor.setActivePlugin(nil)
        #expect(editor.activePluginName == nil)
        #expect(editor.declaredPluginName == nil)
        try FileManager.default.moveItem(at: pkg, to: moved)

        editor.projectURL = moved

        #expect(editor.activePluginName == nil)
        #expect(editor.declaredPluginName == nil)
        #expect(editor.projectId == ProjectIdentity.existingUUID(for: moved))
        #expect(editor.workingRoot != nil)
    }

    @Test("retargeting to a different project refreshes the format declaration")
    func retargetingDifferentProjectRefreshesDeclaration() throws {
        let first = try tempPackage(pipelineName: nil)
        let second = try tempPackage(pipelineName: nil)
        try ProjectPluginSettings.setActivePlugin(
            nil,
            projectURL: second
        )
        let editor = EditorViewModel()
        editor.projectURL = first
        let firstKey = try #require(editor.openWorkingCopyKey)
        defer {
            editor.releaseWorkingCopy()
            ProjectWorkingCopy.discard(key: firstKey)
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        #expect(editor.declaredPluginName == "musicvideo")

        editor.projectURL = second

        #expect(editor.activePluginName == nil)
        #expect(editor.declaredPluginName == nil)
        #expect(editor.projectId == ProjectIdentity.existingUUID(for: second))
    }

    @Test("checkpoint keeps the saved package untouched and recovers every editable tier")
    func checkpointRecoversFullWorkingState() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }

        let savedTimeline = try Data(
            contentsOf: pkg.appendingPathComponent(Project.timelineFilename)
        )
        let home = try ProjectWorkingCopy.open(key: key, packageURL: pkg).home
        var editedTimeline = Timeline()
        editedTimeline.width = 4096
        let editedData = try JSONEncoder().encode(editedTimeline)
        let unsavedMedia = home.appendingPathComponent(Project.mediaDirectoryName)
            .appendingPathComponent("unsaved.mov")
        try Data("unsaved-media".utf8).write(to: unsavedMedia)

        try ProjectWorkingCopy.checkpoint(
            key: key,
            snapshot: .init(
                timeline: editedData,
                manifest: try JSONEncoder().encode(MediaManifest()),
                generationLog: try JSONEncoder().encode(GenerationLog()),
                thumbnail: Data("thumbnail".utf8),
                chatSessionFiles: [("unsaved.json", Data("{\"unsaved\":true}".utf8))]
            )
        )

        #expect(try Data(
            contentsOf: pkg.appendingPathComponent(Project.timelineFilename)
        ) == savedTimeline)
        #expect(!FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent(Project.mediaDirectoryName)
                .appendingPathComponent("unsaved.mov").path
        ))

        let recovered = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        #expect(recovered.recoveredUnsaved)
        #expect(try JSONDecoder().decode(
            Timeline.self,
            from: Data(contentsOf: recovered.home.appendingPathComponent(Project.timelineFilename))
        ).width == 4096)
        #expect(FileManager.default.fileExists(atPath: unsavedMedia.path))
        #expect(FileManager.default.fileExists(
            atPath: recovered.home.appendingPathComponent(ChatSessionStore.dirName)
                .appendingPathComponent("unsaved.json").path
        ))
        #expect(try Data(
            contentsOf: recovered.home.appendingPathComponent(Project.thumbnailFilename)
        ) == Data("thumbnail".utf8))
    }

    @Test("checkpoint marks recovery dirty before a later component write can fail")
    func failedCheckpointRemainsRecoverable() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }

        _ = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        var editedTimeline = Timeline()
        editedTimeline.width = 3000

        #expect(throws: (any Error).self) {
            try ProjectWorkingCopy.checkpoint(
                key: key,
                snapshot: .init(
                    timeline: try JSONEncoder().encode(editedTimeline),
                    manifest: try JSONEncoder().encode(MediaManifest()),
                    generationLog: try JSONEncoder().encode(GenerationLog()),
                    thumbnail: nil,
                    chatSessionFiles: [("missing-parent/session.json", Data())]
                )
            )
        }

        let recovered = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        #expect(recovered.recoveredUnsaved)
        #expect(try JSONDecoder().decode(
            Timeline.self,
            from: Data(contentsOf: recovered.home.appendingPathComponent(Project.timelineFilename))
        ).width == 3000)
    }

    @Test("persist replaces the package with the complete working state and no recovery metadata")
    func persistFullWorkingState() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }

        let home = try ProjectWorkingCopy.open(key: key, packageURL: pkg).home
        let unsavedMedia = home.appendingPathComponent(Project.mediaDirectoryName)
            .appendingPathComponent("new.mov")
        try Data("new-media".utf8).write(to: unsavedMedia)
        try Data("partial".utf8).write(
            to: home.appendingPathComponent(Project.mediaDirectoryName)
                .appendingPathComponent(".import-crashed.partial")
        )
        let songSwap = home.appendingPathComponent(DataRootResolver.pipelineDirname)
            .appendingPathComponent(".song-crashed.partial", isDirectory: true)
        try FileManager.default.createDirectory(
            at: songSwap,
            withIntermediateDirectories: true
        )
        try Data("partial-song".utf8).write(
            to: songSwap.appendingPathComponent("replacement.wav")
        )
        try ProjectWorkingCopy.markDirty(key: key)
        try ProjectWorkingCopy.persist(key: key, to: pkg)

        #expect(try Data(
            contentsOf: pkg.appendingPathComponent(Project.mediaDirectoryName)
                .appendingPathComponent("new.mov")
        ) == Data("new-media".utf8))
        #expect(FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent(ChatSessionStore.dirName)
                .appendingPathComponent("saved.json").path
        ))
        #expect(FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent(DataRootResolver.pipelineDirname)
                .appendingPathComponent("bible.yaml").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent(".ngv-materialized").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent(".ngv-dirty").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent(Project.mediaDirectoryName)
                .appendingPathComponent(".import-crashed.partial").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent(DataRootResolver.pipelineDirname)
                .appendingPathComponent(".song-crashed.partial").path
        ))
    }

    @Test("a successful save clears crash recovery and refreshes stale clean state")
    func savedCopyIsNotRecovered() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }

        let home = try ProjectWorkingCopy.open(key: key, packageURL: pkg).home
        try ProjectWorkingCopy.markDirty(key: key)
        try ProjectWorkingCopy.persist(key: key, to: pkg)
        ProjectWorkingCopy.markSaved(key: key)
        let stale = home.appendingPathComponent(Project.mediaDirectoryName)
            .appendingPathComponent("stale-after-save.mov")
        try Data("stale".utf8).write(to: stale)

        let reopened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        #expect(!reopened.recoveredUnsaved)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
    }

    @Test("a deferred discard cannot delete a reopened working copy")
    func staleGenerationCannotDiscardReopenedCopy() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer {
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: pkg)
        }

        let first = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        try ProjectWorkingCopy.markDirty(key: key)
        let reopened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)

        #expect(first.generation != reopened.generation)
        #expect(
            ProjectWorkingCopy.discard(
                key: key,
                ifGeneration: first.generation
            ) == false
        )
        #expect(FileManager.default.fileExists(atPath: reopened.home.path))
        #expect(
            ProjectWorkingCopy.discard(
                key: key,
                ifGeneration: reopened.generation
            )
        )
        #expect(!FileManager.default.fileExists(atPath: reopened.home.path))
    }

    @Test("discard recovery atomically restores the last saved full package")
    func discardRecoveryRestoresSavedState() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }

        let home = try ProjectWorkingCopy.open(key: key, packageURL: pkg).home
        let unsaved = home.appendingPathComponent(Project.mediaDirectoryName)
            .appendingPathComponent("discard-me.mov")
        try Data("unsaved".utf8).write(to: unsaved)
        try ProjectWorkingCopy.markDirty(key: key)

        let restored = try ProjectWorkingCopy.rematerialize(key: key, packageURL: pkg)
        #expect(!FileManager.default.fileExists(atPath: unsaved.path))
        #expect(FileManager.default.fileExists(
            atPath: restored.appendingPathComponent(Project.mediaDirectoryName)
                .appendingPathComponent("saved.mov").path
        ))
        let reopened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        #expect(!reopened.recoveredUnsaved)
    }

    @Test("Save As copies the complete working state and mints an independent identity")
    func saveAsCopiesFullStateWithNewIdentity() throws {
        let source = try tempPackage()
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("ngv-save-as-\(UUID().uuidString).ngv", isDirectory: true)
        let key = uniqueKey()
        defer {
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }

        let sourceID = try ProjectIdentity.uuid(for: source)
        let home = try ProjectWorkingCopy.open(key: key, packageURL: source).home
        let unsaved = home.appendingPathComponent(Project.mediaDirectoryName)
            .appendingPathComponent("save-as.mov")
        try Data("save-as".utf8).write(to: unsaved)
        try ProjectWorkingCopy.markDirty(key: key)

        try ProjectWorkingCopy.persist(
            key: key,
            to: destination,
            mintNewIdentity: true
        )

        #expect(try ProjectIdentity.uuid(for: destination) != sourceID)
        #expect(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent(Project.mediaDirectoryName)
                .appendingPathComponent("save-as.mov").path
        ))
        #expect(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent(DataRootResolver.pipelineDirname)
                .appendingPathComponent("bible.yaml").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: source.appendingPathComponent(Project.mediaDirectoryName)
                .appendingPathComponent("save-as.mov").path
        ))
    }

    @Test("an incomplete working copy cannot damage the last saved package")
    func incompletePersistLeavesPackageUntouched() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let original = try Data(
            contentsOf: pkg.appendingPathComponent(Project.timelineFilename)
        )
        let home = try ProjectWorkingCopy.open(key: key, packageURL: pkg).home
        try FileManager.default.removeItem(
            at: home.appendingPathComponent(Project.timelineFilename)
        )

        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try ProjectWorkingCopy.persist(key: key, to: pkg)
        }
        #expect(try Data(
            contentsOf: pkg.appendingPathComponent(Project.timelineFilename)
        ) == original)
    }

    @Test("a package symlink is rejected instead of escaping the working copy")
    func packageSymlinkIsRejected() throws {
        let pkg = try tempPackage()
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("ngv-outside-\(UUID().uuidString)")
        let key = uniqueKey()
        defer {
            ProjectWorkingCopy.discard(key: key)
            try? FileManager.default.removeItem(at: pkg)
            try? FileManager.default.removeItem(at: outside)
        }
        try Data("outside".utf8).write(to: outside)
        let link = pkg.appendingPathComponent(Project.mediaDirectoryName)
            .appendingPathComponent("linked.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        }
        #expect(try Data(contentsOf: outside) == Data("outside".utf8))
    }

    @Test("a project from a newer app is refused before anything is written", arguments: [
        ("pipeline/brief.yaml", "schema: brief/v9\n"),
        ("pipeline/bible/bible.yaml", "schema: bible/v99\n"),
        ("pipeline/storyboard/current.v2.yaml", "schema: storyboard/v3\n"),
        ("pipeline/shotlist/v1.v6.yaml", "schema: shotlist/v6\n"),
        ("ngv.json", #"{"productionContract":{"id":"core.production.v2","version":"2.1.0"}}"#),
        ("media.json", #"{"version":99,"entries":[],"folders":[],"laterField":"kept"}"#),
        ("generation-log.json", #"{"version":99,"entries":[],"spendEvents":[],"laterField":"kept"}"#),
        ("pipeline/production-knowledge-pin.json", #"{"revision":"99.0.0"}"#),
        ("pipeline/production-knowledge-pin.json", #"{"revision":"3.8.1"}"#),
    ])
    func newerProjectStaysUnchanged(path: String, contents: String) async throws {
        let pkg = try tempPackage()
        defer { try? FileManager.default.removeItem(at: pkg) }
        try FileManager.default.removeItem(at: pkg.appendingPathComponent(ProjectPluginSettings.filename))
        let file = pkg.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)
        let before = try packageFiles(pkg)

        let error = await #expect(throws: ProjectWorkingCopy.PersistError.self) {
            _ = try await VideoProject.load(from: pkg, agentService: AgentService(refreshBackendStatusOnInit: false))
        }
        #expect(error?.errorDescription == "This project can't be opened in this version of NexGenVideo.")
        #expect(error?.recoverySuggestion?.contains("Update NexGenVideo") == true)
        #expect(try packageFiles(pkg) == before)
    }

    // MARK: - Changes that belong together

    private func songChange(_ name: String) -> WorkingCopyCommit.Change {
        .init(
            files: [(Project.timelineFilename, Data(name.utf8)), (Project.manifestFilename, Data(name.utf8)), ("retired.json", nil)],
            folders: [("pipeline/audio", { directory in
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try Data(name.utf8).write(to: directory.appendingPathComponent("\(name).wav"))
            })]
        )
    }

    private func songState(in home: URL) throws -> [String] {
        let audio = try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("pipeline/audio").path)
        return try [Project.timelineFilename, Project.manifestFilename].map {
            try String(contentsOf: home.appendingPathComponent($0), encoding: .utf8)
        } + audio + (FileManager.default.fileExists(atPath: home.appendingPathComponent("retired.json").path) ? ["retired"] : [])
    }

    private func openWithSong(_ pkg: URL, key: String) throws -> URL {
        let home = try ProjectWorkingCopy.open(key: key, packageURL: pkg).home
        try WorkingCopyCommit.perform(songChange("first"), in: home)
        try Data().write(to: home.appendingPathComponent("retired.json"))
        try ProjectWorkingCopy.markDirty(key: key)
        return home
    }

    @Test("a crash before a change is decided leaves everything on the previous state")
    func undecidedChangeHasNoEffect() throws {
        let pkg = try tempPackage(), key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let home = try openWithSong(pkg, key: key)
        _ = try WorkingCopyCommit.stage(songChange("second"), in: home)

        #expect(try ProjectWorkingCopy.open(key: key, packageURL: pkg).recoveredUnsaved)
        #expect(try songState(in: home) == ["first", "first", "first.wav", "retired"])
        #expect(try !FileManager.default.contentsOfDirectory(atPath: home.path).contains { $0.hasPrefix(WorkingCopyCommit.name) })
    }

    @Test("a crash after a change is decided is completed on the next open", arguments: ["nothing", "folder", "folder and file"])
    func decidedChangeIsCompleted(applied: String) throws {
        let pkg = try tempPackage(), key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let home = try openWithSong(pkg, key: key)
        try WorkingCopyCommit.decide(try WorkingCopyCommit.stage(songChange("second"), in: home))
        let decided = home.appendingPathComponent(WorkingCopyCommit.name), fm = FileManager.default
        if applied != "nothing" {
            // The state a swap leaves: new folder in place, previous one among the staged items.
            let audio = home.appendingPathComponent("pipeline/audio"), item = decided.appendingPathComponent("folder-0")
            let previous = decided.appendingPathComponent("previous")
            try fm.moveItem(at: audio, to: previous)
            try fm.moveItem(at: item, to: audio)
            try fm.moveItem(at: previous, to: item)
        }
        if applied == "folder and file" {
            _ = try fm.replaceItemAt(home.appendingPathComponent(Project.timelineFilename), withItemAt: decided.appendingPathComponent("file-0"))
        }

        #expect(try ProjectWorkingCopy.open(key: key, packageURL: pkg).recoveredUnsaved)
        #expect(try songState(in: home) == ["second", "second", "second.wav"])
        #expect(!fm.fileExists(atPath: decided.path))
    }

    @Test("a change that fails while it is installed leaves the previous state everywhere")
    func failedInstallIsTakenBack() throws {
        let pkg = try tempPackage(), key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let home = try openWithSong(pkg, key: key)
        let absent = home.appendingPathComponent("absent", isDirectory: true)
        var change = songChange("second")
        // Its parent is missing, so it fails after the song folder is already in place.
        change.folders.append(("absent/audio", { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false) }))
        #expect(throws: (any Error).self) { try ProjectWorkingCopy.commit(key: key, change: change) }
        #expect(try songState(in: home) == ["first", "first", "first.wav", "retired"])
        #expect(!WorkingCopyCommit.isUnsettled(home))
        #expect(try ProjectWorkingCopy.open(key: key, packageURL: pkg).recoveredUnsaved)
        #expect(try songState(in: home) == ["first", "first", "first.wav", "retired"])

        try FileManager.default.createDirectory(at: absent, withIntermediateDirectories: false)
        try ProjectWorkingCopy.commit(key: key, change: change)
        #expect(try songState(in: home) == ["second", "second", "second.wav"])
    }

    private static let newerList = Data(#"{"version":99,"entries":[],"folders":[],"laterField":"kept"}"#.utf8)
    private static let newerPreferences = Data(#"{"schema":2,"preferred":{"video_from_text":{"id":"fal-ai/veo3"}}}"#.utf8)

    @Test("a media list a newer app writes while a change is prepared or installed stays", arguments: ["prepared", "installed"])
    func newerListWrittenDuringAChangeStays(moment: String) throws {
        let pkg = try tempPackage(), key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let home = try openWithSong(pkg, key: key)
        let list = home.appendingPathComponent(Project.manifestFilename)
        var change = songChange("second")
        if moment == "prepared" {
            change.folders.append(("extra", {
                try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false)
                try Self.newerList.write(to: list, options: .atomic)
            }))
        }
        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try WorkingCopyCommit.perform(change, in: home, beforeInstall: {
                if moment == "installed" { try Self.newerList.write(to: list, options: .atomic) }
            })
        }
        #expect(try songState(in: home) == ["first", String(decoding: Self.newerList, as: UTF8.self), "first.wav", "retired"])
        #expect(!WorkingCopyCommit.isUnsettled(home))
        #expect(try Data(contentsOf: list) == Self.newerList)
    }

    @Test("completing or taking back an interrupted change keeps what a newer app wrote since", arguments: [
        (false, false), (false, true), (true, true),
    ])
    func newerListSurvivesRecovery(reverting: Bool, installed: Bool) throws {
        let pkg = try tempPackage(), key = uniqueKey(), fm = FileManager.default
        defer { ProjectWorkingCopy.discard(key: key); try? fm.removeItem(at: pkg) }
        let home = try openWithSong(pkg, key: key)
        try WorkingCopyCommit.decide(try WorkingCopyCommit.stage(songChange("second"), in: home))
        let decided = home.appendingPathComponent(WorkingCopyCommit.name)
        if installed {
            for (path, item) in [("pipeline/audio", "folder-0"), (Project.timelineFilename, "file-0"), (Project.manifestFilename, "file-1")] {
                let destination = home.appendingPathComponent(path), staged = decided.appendingPathComponent(item)
                let previous = decided.appendingPathComponent("previous")
                try fm.moveItem(at: destination, to: previous)
                try fm.moveItem(at: staged, to: destination)
                try fm.moveItem(at: previous, to: staged)
            }
            try fm.moveItem(at: home.appendingPathComponent("retired.json"), to: decided.appendingPathComponent("file-2"))
        }
        if reverting { try fm.moveItem(at: decided, to: home.appendingPathComponent(WorkingCopyCommit.revertName)) }
        try Self.newerList.write(to: home.appendingPathComponent(Project.manifestFilename), options: .atomic)

        // Refused as a newer project, not set aside as damaged.
        let error = #expect(throws: ProjectWorkingCopy.PersistError.self) { try ProjectWorkingCopy.open(key: key, packageURL: pkg) }
        #expect(error?.recoverySuggestion?.contains("Update NexGenVideo") == true)
        let list = String(decoding: Self.newerList, as: UTF8.self)
        #expect(try songState(in: home) == (installed && !reverting
            ? ["second", list, "second.wav"] : ["first", list, "first.wav", "retired"]))
        #expect(!WorkingCopyCommit.isUnsettled(home))
    }

    @Test("newer model preferences stay while the rest of a change is written", arguments: ["before", "installed", "interrupted"])
    func newerPreferencesDoNotStopAChange(moment: String) throws {
        let pkg = try tempPackage(), key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let home = try openWithSong(pkg, key: key)
        let preferences = home.appendingPathComponent(ProjectModelPreferences.filename)
        for data in [nil, Data(#"{"preferred":{},"schema":1}"#.utf8)] as [Data?] {
            try? FileManager.default.removeItem(at: preferences)
            var change = songChange(data == nil ? "second" : "third")
            change.files.append((ProjectModelPreferences.filename, data))
            func newerAppWrites() throws { try Self.newerPreferences.write(to: preferences, options: .atomic) }
            if moment == "before" { try newerAppWrites() }
            if moment == "interrupted" {
                try WorkingCopyCommit.decide(try WorkingCopyCommit.stage(change, in: home))
                try newerAppWrites()
                try WorkingCopyCommit.finishInterrupted(in: home)
            } else {
                try WorkingCopyCommit.perform(change, in: home, beforeInstall: { if moment == "installed" { try newerAppWrites() } })
            }
            #expect(try Data(contentsOf: preferences) == Self.newerPreferences)
            #expect(try songState(in: home).first == (data == nil ? "second" : "third"))
        }
    }

    @Test("taking a change back also restores the files it removed")
    func interruptedRevertIsCompleted() throws {
        let pkg = try tempPackage(), key = uniqueKey(), fm = FileManager.default
        defer { ProjectWorkingCopy.discard(key: key); try? fm.removeItem(at: pkg) }
        let home = try openWithSong(pkg, key: key)
        try WorkingCopyCommit.decide(try WorkingCopyCommit.stage(songChange("second"), in: home))
        let decided = home.appendingPathComponent(WorkingCopyCommit.name)
        func exchange(_ path: String, _ item: String) throws {
            let destination = home.appendingPathComponent(path), staged = decided.appendingPathComponent(item)
            let previous = decided.appendingPathComponent("previous")
            try fm.moveItem(at: destination, to: previous)
            try fm.moveItem(at: staged, to: destination)
            try fm.moveItem(at: previous, to: staged)
        }
        try exchange("pipeline/audio", "folder-0")
        try exchange(Project.timelineFilename, "file-0")
        try fm.moveItem(at: home.appendingPathComponent("retired.json"), to: decided.appendingPathComponent("file-2"))
        try fm.moveItem(at: decided, to: home.appendingPathComponent(WorkingCopyCommit.revertName))

        #expect(try ProjectWorkingCopy.open(key: key, packageURL: pkg).recoveredUnsaved)
        #expect(try songState(in: home) == ["first", "first", "first.wav", "retired"])
        #expect(try !fm.contentsOfDirectory(atPath: home.path).contains { $0.hasPrefix(WorkingCopyCommit.name) })
    }

    @Test("a change that can't be taken back completely moves nothing", arguments: ["folder-0", "file-2"])
    func damagedRevertMovesNothing(missing: String) throws {
        let pkg = try tempPackage(), key = uniqueKey(), fm = FileManager.default
        defer { ProjectWorkingCopy.discard(key: key); try? fm.removeItem(at: pkg) }
        let home = try openWithSong(pkg, key: key)
        try WorkingCopyCommit.decide(try WorkingCopyCommit.stage(songChange("second"), in: home))
        let decided = home.appendingPathComponent(WorkingCopyCommit.name)
        // Installed everywhere, then one of the kept originals is lost.
        for (path, item) in [("pipeline/audio", "folder-0"), (Project.timelineFilename, "file-0"), (Project.manifestFilename, "file-1")] {
            let destination = home.appendingPathComponent(path), staged = decided.appendingPathComponent(item)
            let previous = decided.appendingPathComponent("previous")
            try fm.moveItem(at: destination, to: previous)
            try fm.moveItem(at: staged, to: destination)
            try fm.moveItem(at: previous, to: staged)
        }
        try fm.moveItem(at: home.appendingPathComponent("retired.json"), to: decided.appendingPathComponent("file-2"))
        try fm.removeItem(at: decided.appendingPathComponent(missing))
        try fm.moveItem(at: decided, to: home.appendingPathComponent(WorkingCopyCommit.revertName))

        #expect(throws: WorkingCopyCommit.CommitError.self) { try WorkingCopyCommit.finishInterrupted(in: home) }
        #expect(try songState(in: home) == ["second", "second", "second.wav"])
        #expect(WorkingCopyCommit.isUnsettled(home))
    }

    @Test("a damaged unfinished change moves the unsaved work to the Trash and the saved project opens again",
          arguments: ["commit.json", "file-1", "folder-0"])
    func damagedChangeIsSetAside(damaged: String) throws {
        let pkg = try tempPackage(), key = uniqueKey(), fm = FileManager.default
        let kept = fm.temporaryDirectory.appendingPathComponent("trash-\(UUID().uuidString)", isDirectory: true)
        defer { ProjectWorkingCopy.discard(key: key); try? fm.removeItem(at: pkg); try? fm.removeItem(at: kept) }
        let home = try openWithSong(pkg, key: key)
        try WorkingCopyCommit.decide(try WorkingCopyCommit.stage(songChange("second"), in: home))
        let item = home.appendingPathComponent(WorkingCopyCommit.name).appendingPathComponent(damaged)
        if damaged == "commit.json" { try Data("{".utf8).write(to: item) } else { try fm.removeItem(at: item) }

        #expect(throws: WorkingCopyCommit.CommitError.self) {
            try ProjectWorkingCopy.open(key: key, packageURL: pkg, trash: { _ in throw CocoaError(.featureUnsupported) })
        }
        #expect(try songState(in: home) == ["first", "first", "first.wav", "retired"])

        let error = #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try ProjectWorkingCopy.open(key: key, packageURL: pkg, trash: { try fm.moveItem(at: $0, to: kept) })
        }
        #expect(error?.errorDescription?.contains("in the Trash") == true)
        #expect(try songState(in: kept) == ["first", "first", "first.wav", "retired"])
        #expect(fm.fileExists(atPath: kept.appendingPathComponent("Unfinished Change/file-0").path))
        #expect(try !ProjectWorkingCopy.open(key: key, packageURL: pkg).recoveredUnsaved)
    }

    @Test("an unfinished change never reaches the saved package")
    func unfinishedChangeStaysOutOfThePackage() throws {
        let pkg = try tempPackage(), key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let home = try openWithSong(pkg, key: key)
        _ = try WorkingCopyCommit.stage(songChange("third"), in: home)
        try WorkingCopyCommit.decide(try WorkingCopyCommit.stage(songChange("second"), in: home))
        try ProjectWorkingCopy.persist(key: key, to: pkg)
        #expect(try songState(in: pkg) == ["second", "second", "second.wav"])
        #expect(try !FileManager.default.contentsOfDirectory(atPath: pkg.path).contains { $0.hasPrefix(WorkingCopyCommit.name) })
        #expect(ProjectWorkingCopy.isPackageRuntimePath(WorkingCopyCommit.name + "/file-0"))
        #expect(!ProjectWorkingCopy.isPackageRuntimePath("pipeline/" + WorkingCopyCommit.name))
    }

    @Test("a working copy that changed during its upgrade is not replaced")
    func transactionRefusesAChangedSource() throws {
        let pkg = try tempPackage(), key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let home = try ProjectWorkingCopy.open(key: key, packageURL: pkg).home
        let edit = home.appendingPathComponent(DataRootResolver.pipelineDirname).appendingPathComponent("bible.yaml")
        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try ProjectWorkingCopy.transact(key: key) { staging in
                try Data("migrated".utf8).write(to: staging.appendingPathComponent("migrated.txt"))
                try Data("edited meanwhile".utf8).write(to: edit)
            }
        }
        #expect(try String(contentsOf: edit, encoding: .utf8) == "edited meanwhile")
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("migrated.txt").path))
    }

    @Test("an edit of the same size and date still stops the upgrade")
    func transactionRefusesAnInconspicuousEdit() throws {
        let pkg = try tempPackage(), key = uniqueKey(), fm = FileManager.default
        defer { ProjectWorkingCopy.discard(key: key); try? fm.removeItem(at: pkg) }
        let home = try ProjectWorkingCopy.open(key: key, packageURL: pkg).home
        let edit = home.appendingPathComponent("note.txt")
        try Data("before".utf8).write(to: edit)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: edit.path)
        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try ProjectWorkingCopy.transact(key: key) { _ in
                try Data("edited".utf8).write(to: edit)
                try fm.setAttributes([.modificationDate: date], ofItemAtPath: edit.path)
            }
        }
        #expect(try String(contentsOf: edit, encoding: .utf8) == "edited")
    }

    @Test("Recovery is not replaced by a saved project from a newer app")
    func rematerializeRefusesANewerProject() throws {
        let pkg = try tempPackage(), key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        let opened = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        let edit = opened.home.appendingPathComponent("edit.txt")
        try Data("unsaved".utf8).write(to: edit)
        try Data(#"{"version":99,"entries":[],"folders":[]}"#.utf8).write(to: pkg.appendingPathComponent(Project.manifestFilename))
        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try ProjectWorkingCopy.prepareRematerialization(key: key, packageURL: pkg, expectedGeneration: opened.generation) { _ in }
        }
        #expect(throws: ProjectWorkingCopy.PersistError.self) { try ProjectWorkingCopy.rematerialize(key: key, packageURL: pkg) }
        #expect(try String(contentsOf: edit, encoding: .utf8) == "unsaved")
    }

    @Test("a media list from a newer app is not decoded")
    func newerMediaListIsNotDecoded() throws {
        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try JSONDecoder().decode(MediaManifest.self, from: Data(#"{"version":8,"entries":[],"folders":[]}"#.utf8))
        }
        let current = Data(#"{"version":\#(MediaManifest.currentVersion),"entries":[],"folders":[]}"#.utf8)
        #expect(try JSONDecoder().decode(MediaManifest.self, from: current).version == MediaManifest.currentVersion)
    }

    // MARK: - Cancelled upgrades

    private struct InterruptedUpgrade {
        let package: URL
        let key: String
        let source: ProjectPackBinding
        let home: URL
    }

    private func interruptedUpgrade(targetSchema: String) throws -> InterruptedUpgrade {
        let pkg = try tempPackage(pipelineName: nil)
        let source = try musicvideoBinding(version: "0.5.0", schema: "musicvideo/1.0.0")
        let target = try musicvideoBinding(version: "0.5.1", schema: targetSchema)
        try ProjectPluginSettings.setActivePlugin(source, projectURL: pkg)
        let key = try ProjectIdentity.key(for: pkg)
        let home = try ProjectWorkingCopy.open(key: key, packageURL: pkg).home
        UserDefaults.standard.set(try JSONEncoder().encode(ProjectPackMigration.Request(source: source, target: target)),
            forKey: ProjectPackMigration.keyPrefix + key)
        try ProjectWorkingCopy.transact(key: key) { staging in
            try ProjectPluginSettings.setActivePlugin(target, projectURL: staging)
            try Data("unsaved edit".utf8).write(to: staging.appendingPathComponent("edit.txt"))
        }
        return .init(package: pkg, key: key, source: source, home: home)
    }

    private func clean(_ upgrade: InterruptedUpgrade) {
        UserDefaults.standard.removeObject(forKey: ProjectPackMigration.keyPrefix + upgrade.key)
        ProjectWorkingCopy.discard(key: upgrade.key)
        try? FileManager.default.removeItem(at: upgrade.package)
    }

    @Test("cancelling a version-only upgrade keeps the unsaved work on the previous version")
    func cancelKeepsUnsavedWork() throws {
        let upgrade = try interruptedUpgrade(targetSchema: "musicvideo/1.0.0")
        defer { clean(upgrade) }
        let setAside = try ProjectPackMigration.cancelUpgrade(projectURL: upgrade.package) { _ in Issue.record("nothing belongs in the Trash") }
        #expect(setAside == nil)
        #expect(ProjectPackMigration.request(for: upgrade.package) == nil)
        let reopened = try ProjectWorkingCopy.open(key: upgrade.key, packageURL: upgrade.package)
        #expect(reopened.recoveredUnsaved)
        #expect(ProjectPluginSettings.bindingResolution(projectURL: reopened.home) == .bound(upgrade.source))
        #expect(try String(contentsOf: reopened.home.appendingPathComponent("edit.txt"), encoding: .utf8) == "unsaved edit")
    }

    @Test("cancelling a converting upgrade moves the converted work to the Trash as its own project")
    func cancelSetsConvertedWorkAside() throws {
        let upgrade = try interruptedUpgrade(targetSchema: "musicvideo/1.1.0")
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("trash-\(UUID().uuidString)", isDirectory: true)
        defer { clean(upgrade); try? FileManager.default.removeItem(at: kept) }
        let work = try ProjectPackMigration.cancelUpgrade(projectURL: upgrade.package) { copy in
            #expect(FileManager.default.fileExists(atPath: upgrade.home.path))
            #expect(copy.pathExtension == Project.fileExtension)
            try FileManager.default.moveItem(at: copy, to: kept)
        }
        #expect(work?.name.contains(upgrade.package.deletingPathExtension().lastPathComponent) == true)
        #expect(work?.opens == true && work?.explanation.contains("opens as a project") == true)
        #expect(try String(contentsOf: kept.appendingPathComponent("edit.txt"), encoding: .utf8) == "unsaved edit")
        #expect(ProjectIdentity.existingKey(for: kept) != nil && ProjectIdentity.existingKey(for: kept) != upgrade.key)
        #expect(ProjectPackMigration.request(for: upgrade.package) == nil)
        let reopened = try ProjectWorkingCopy.open(key: upgrade.key, packageURL: upgrade.package)
        #expect(!reopened.recoveredUnsaved)
        #expect(ProjectPluginSettings.bindingResolution(projectURL: reopened.home) == .bound(upgrade.source))
    }

    @Test("a Trash that refuses the converted work leaves the upgrade and the work in place")
    func failedCancelChangesNothing() throws {
        let upgrade = try interruptedUpgrade(targetSchema: "musicvideo/1.1.0")
        defer { clean(upgrade) }
        #expect(throws: CocoaError.self) {
            try ProjectPackMigration.cancelUpgrade(projectURL: upgrade.package) { _ in throw CocoaError(.featureUnsupported) }
        }
        #expect(ProjectPackMigration.request(for: upgrade.package) != nil)
        #expect(try String(contentsOf: upgrade.home.appendingPathComponent("edit.txt"), encoding: .utf8) == "unsaved edit")
    }

    @Test("work done while the converted copy moves to the Trash is kept")
    func editDuringSetAsideIsKept() throws {
        let upgrade = try interruptedUpgrade(targetSchema: "musicvideo/1.1.0")
        defer { clean(upgrade) }
        let edit = upgrade.home.appendingPathComponent("edit.txt")
        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try ProjectPackMigration.cancelUpgrade(projectURL: upgrade.package) { _ in try Data("newer edit".utf8).write(to: edit) }
        }
        #expect(try String(contentsOf: edit, encoding: .utf8) == "newer edit")
        #expect(ProjectPackMigration.request(for: upgrade.package) != nil)
    }

    @Test("cancelling with damaged format settings in Recovery keeps the work and frees the project")
    func cancelWithDamagedRecovery() throws {
        let upgrade = try interruptedUpgrade(targetSchema: "musicvideo/1.0.0")
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("trash-\(UUID().uuidString)", isDirectory: true)
        defer { clean(upgrade); try? FileManager.default.removeItem(at: kept) }
        try Data("not json".utf8).write(to: upgrade.home.appendingPathComponent(ProjectPluginSettings.filename))
        let work = try ProjectPackMigration.cancelUpgrade(projectURL: upgrade.package) { try FileManager.default.moveItem(at: $0, to: kept) }
        #expect(work?.opens == false && work?.explanation.contains("can't be opened as a project") == true)
        #expect(try String(contentsOf: kept.appendingPathComponent("edit.txt"), encoding: .utf8) == "unsaved edit")
        #expect(ProjectPackMigration.request(for: upgrade.package) == nil)
        #expect(try !ProjectWorkingCopy.open(key: upgrade.key, packageURL: upgrade.package).recoveredUnsaved)
    }

    @Test("a reinstalled format pack that waits for a restart is named as installed")
    func restartTextNamesAnInstalledPack() {
        let again = LocalPackImport.restartText(for: "Music Video 0.5.0", wasInstalled: true)
        #expect(again.title == "Music Video 0.5.0 is already installed")
        #expect(again.detail.contains("Restart"))
        #expect(LocalPackImport.restartText(for: "Music Video 0.5.0", wasInstalled: false).title == "Restart to use Music Video 0.5.0")
    }

    @Test("format settings that stop an open don't speak of saving")
    func openRefusalSpeaksOfOpening() throws {
        let pkg = try tempPackage()
        defer { try? FileManager.default.removeItem(at: pkg) }
        try Data("not json".utf8).write(to: pkg.appendingPathComponent(ProjectPluginSettings.filename))
        let error = #expect(throws: ProjectFormatSettingsUnavailableError.self) {
            try ProjectPluginSettings.validateProductionContractForOpen(projectURL: pkg)
        }
        #expect(error?.errorDescription?.contains("can't be opened") == true)
        #expect(ProjectFormatSettingsUnavailableError().errorDescription?.contains("can't be saved") == true)
    }

    @Test("a project in the current format is not taken for a newer one")
    func currentProjectIsSupported() throws {
        let pkg = try tempPackage()
        defer { try? FileManager.default.removeItem(at: pkg) }
        let pipeline = pkg.appendingPathComponent(DataRootResolver.pipelineDirname)
        for (path, schema) in [("brief.yaml", "brief/v1"), (ProductionPlanProjectionV1.versionPath(1), "shotlist/v5"),
                               (StoryboardV2.currentPath, "storyboard/v2")] {
            let file = pipeline.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("schema: \(schema)\n".utf8).write(to: file)
        }
        for revision in ProductionKnowledgeRevisionV1.allCases {
            try JSONEncoder().encode(ProductionKnowledgePinV1(revision: revision))
                .write(to: pipeline.appendingPathComponent(ProductionKnowledgePinV1.filename))
            try ProjectWorkingCopy.requireSupportedVersion(pkg)
        }
        try Data("damaged".utf8).write(to: pipeline.appendingPathComponent(ProductionKnowledgePinV1.filename))
        try ProjectWorkingCopy.requireSupportedVersion(pkg)
    }

    @Test("a save is refused when a newer app wrote into the open copy", arguments: [
        ("pipeline/brief.yaml", "schema: brief/v9\n"),
        ("media.json", #"{"version":99,"entries":[],"folders":[],"laterField":"kept"}"#),
        ("generation-log.json", #"{"version":99,"entries":[],"spendEvents":[],"laterField":"kept"}"#),
    ])
    @MainActor func newerFilesInTheOpenCopyAreNeverSaved(path: String, contents: String) async throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let pkg = try Fixtures.prepareProjectPackage(at: directory.appendingPathComponent("Open.ngv"))
        _ = try ProjectScaffold.initProject(home: pkg, name: "Open", mode: .generic)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: pkg)
        let document = try await VideoProject.load(from: pkg, agentService: AgentService(refreshBackendStatusOnInit: false))
        document.makeWindowControllers()
        defer { document.close(); try? FileManager.default.removeItem(at: directory) }
        let working = try #require(document.editorViewModel.workingRoot)
        let file = working.appendingPathComponent(path)
        try Data(contents.utf8).write(to: file)
        let before = try packageFiles(pkg)
        if !path.hasPrefix("pipeline/") {
            // Every edit and chat draft writes this checkpoint, long before the next save or refresh.
            #expect(throws: ProjectWorkingCopy.PersistError.self) { try document.checkpointForProductionUpgrade() }
            let key = try #require(document.editorViewModel.openWorkingCopyKey)
            #expect(throws: ProjectWorkingCopy.PersistError.self) {
                try ProjectWorkingCopy.commit(key: key, change: .init(files: [(path, Data("{}".utf8))]))
            }
            if path == Project.generationLogFilename {
                #expect(throws: ProjectWorkingCopy.PersistError.self) { try document.editorViewModel.persistGenerationLog() }
            }
            #expect(try Data(contentsOf: file) == Data(contents.utf8))
        }

        let error: (any Error)? = await withCheckedContinuation { continuation in
            document.save(to: pkg, ofType: VideoProject.typeIdentifier, for: .saveOperation) { continuation.resume(returning: $0) }
        }
        #expect(error != nil)
        #expect(try packageFiles(pkg) == before)
        #expect(try Data(contentsOf: file) == Data(contents.utf8))

        await document.editorViewModel.refreshEngineState()
        #expect(document.editorViewModel.workingCopyWriteBlockReason?.contains("Update NexGenVideo") == true)
    }

    @Test("a project that lost its project file but keeps production files is refused and stays unchanged")
    func refusesProductionWithoutProjectFile() async throws {
        let pkg = try tempPackage(pipelineName: nil)
        defer { try? FileManager.default.removeItem(at: pkg) }
        try ProjectPluginSettings.setActivePlugin(nil, projectURL: pkg)
        let pipeline = pkg.appendingPathComponent(DataRootResolver.pipelineDirname)
        try FileManager.default.createDirectory(at: pipeline.appendingPathComponent("delivery"), withIntermediateDirectories: true)
        try ProjectPluginSettings.validateProductionContractForOpen(projectURL: pkg)
        try Data("project: demo\n".utf8).write(to: pipeline.appendingPathComponent(PipelineLayout.gatesFile))
        let before = try packageFiles(pkg)
        await #expect(throws: UnsupportedProductionError.self) { _ = try await VideoProject.load(from: pkg) }
        #expect(try packageFiles(pkg) == before)
    }

    private func packageFiles(_ package: URL) throws -> [String: Data] {
        try FileManager.default.subpathsOfDirectory(atPath: package.path).reduce(into: [:]) { files, path in
            let url = package.appendingPathComponent(path)
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return }
            files[path] = try Data(contentsOf: url)
        }
    }

    // MARK: - Idle-data sweep

    /// Build a throwaway store; entries are added by `makeHome`.
    private func tempStore() throws -> URL {
        let store = FileManager.default.temporaryDirectory
            .appendingPathComponent("ngv-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        return store
    }

    /// Create a `p-…` entry in `store`; `ageDays` back-dates BOTH access and modification time (via
    /// utimes) so the idle gate — which uses the later of the two — can be exercised. Set the times
    /// LAST so creating contents can't refresh them.
    @discardableResult
    private func makeHome(in store: URL, key: String, ageDays: Double = 0) throws -> URL {
        let home = store.appendingPathComponent(key, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        if ageDays > 0 {
            let secs = Date(timeIntervalSinceNow: -ageDays * 24 * 3600).timeIntervalSince1970
            var times = [timeval(tv_sec: Int(secs), tv_usec: 0), timeval(tv_sec: Int(secs), tv_usec: 0)]
            _ = utimes(home.path, &times)   // [atime, mtime]
        }
        return home
    }

    @Test("sweep retires a stale entry nobody reopened")
    func sweepRetiresStaleCopy() throws {
        let store = try tempStore()
        defer { try? FileManager.default.removeItem(at: store) }
        let stale = try makeHome(in: store, key: "p-stale", ageDays: 30)

        ProjectWorkingCopy.purgeKeyedStore(store, liveKeys: [], graceInterval: 14 * 24 * 3600)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
    }

    @Test("sweep keeps a freshly-touched entry")
    func sweepKeepsFreshCopy() throws {
        let store = try tempStore()
        defer { try? FileManager.default.removeItem(at: store) }
        let fresh = try makeHome(in: store, key: "p-fresh", ageDays: 1)

        ProjectWorkingCopy.purgeKeyedStore(store, liveKeys: [], graceInterval: 14 * 24 * 3600)
        #expect(FileManager.default.fileExists(atPath: fresh.path))
    }

    @Test("sweep spares an open/recent project's entry even when stale")
    func sweepSparesLiveKey() throws {
        let store = try tempStore()
        defer { try? FileManager.default.removeItem(at: store) }
        let live = try makeHome(in: store, key: "p-open", ageDays: 30)   // idle, but the project is open

        ProjectWorkingCopy.purgeKeyedStore(store, liveKeys: ["p-open"], graceInterval: 14 * 24 * 3600)
        #expect(FileManager.default.fileExists(atPath: live.path))
    }

    @Test("sweep ignores non-project strays")
    func sweepIgnoresStrays() throws {
        let store = try tempStore()
        defer { try? FileManager.default.removeItem(at: store) }
        let stray = try makeHome(in: store, key: "notes-scratch", ageDays: 30)   // no p- prefix

        ProjectWorkingCopy.purgeKeyedStore(store, liveKeys: [], graceInterval: 14 * 24 * 3600)
        #expect(FileManager.default.fileExists(atPath: stray.path))
    }

    // MARK: - Field incident: a save that reported success and wrote no pipeline

    @Test("persisting a key with no working copy FAILS instead of silently writing nothing")
    func persistWithUnknownKeyThrows() throws {
        // The incident: mid-save the package's id was momentarily unreadable, so the key was re-derived
        // and came back as a FRESH identity. `persist` found no such working copy, returned quietly, and
        // the save reported success — the package went to disk without bible/shotlist/analysis/renders
        // while the real data sat under the previous key. Failing loudly keeps the last good package.
        let pkg = try tempPackage()
        defer { try? FileManager.default.removeItem(at: pkg) }
        try FileManager.default.removeItem(at: pkg.appendingPathComponent(DataRootResolver.pipelineDirname))

        #expect(throws: ProjectWorkingCopy.PersistError.self) {
            try ProjectWorkingCopy.persist(key: uniqueKey(), to: pkg)   // key names no working copy
        }
        // …and it must not have left a half-written pipeline behind.
        #expect(!FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent(DataRootResolver.pipelineDirname).path))
    }

    @Test("a working copy with no pipeline yet is not an error — nothing to sync")
    func persistWithoutPipelineIsFine() throws {
        let pkg = try tempPackage(pipelineName: nil)
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }
        _ = try ProjectWorkingCopy.open(key: key, packageURL: pkg)

        try ProjectWorkingCopy.persist(key: key, to: pkg)
        #expect(FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent(Project.timelineFilename).path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: pkg.appendingPathComponent(DataRootResolver.pipelineDirname).path
        ))
    }

    @Test("a successful persist really lands the pipeline in the package")
    func persistLandsInPackage() throws {
        let pkg = try tempPackage()
        let key = uniqueKey()
        defer { ProjectWorkingCopy.discard(key: key); try? FileManager.default.removeItem(at: pkg) }

        _ = try ProjectWorkingCopy.open(key: key, packageURL: pkg)
        let live = ProjectWorkingCopy.home(key).appendingPathComponent(DataRootResolver.pipelineDirname)
        try "measured".write(
            to: live.appendingPathComponent("analysis.json"), atomically: true, encoding: .utf8)

        try ProjectWorkingCopy.persist(key: key, to: pkg)

        let landed = pkg.appendingPathComponent(DataRootResolver.pipelineDirname)
            .appendingPathComponent("analysis.json")
        #expect(FileManager.default.fileExists(atPath: landed.path))
        #expect(try String(contentsOf: landed, encoding: .utf8) == "measured")
    }
}
