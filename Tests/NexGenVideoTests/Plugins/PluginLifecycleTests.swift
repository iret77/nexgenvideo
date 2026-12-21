import Foundation
import Testing

@testable import NexGenVideo

@Suite("Format-pack lifecycle")
struct PluginLifecycleTests {
    private func binding(
        id: String = "musicvideo",
        version: String,
        schema: String
    ) -> ProjectPackBinding {
        ProjectPackBinding(
            id: id,
            version: version,
            projectSchema: schema
        )!
    }

    private func catalogEntry(id: String, checksum: String) -> PluginCatalog.Entry {
        PluginCatalog.Entry(id: id, displayName: "Music Video", tagline: "", version: "0.5.8",
            projectSchema: "\(id)/3.0.0", migratesFrom: ["\(id)/2.0.0"], minAppVersion: "0.5.8",
            url: URL(string: "https://example.invalid/pack.zip")!, sha256: checksum)
    }

    private func installed(id: String, minimum: String = "0.5.8") -> InstalledPluginRecord {
        let state = PluginGate.versionCheck(minAppVersion: minimum, appVersion: "0.5.8")
            .map { InstalledPluginRecord.State.incompatible($0) } ?? .loaded
        return InstalledPluginRecord(id: id, displayName: "Music Video", tagline: "", headline: "", benefit: "",
            version: "0.5.8", projectSchema: "\(id)/2.0.0", migratesFrom: [], minAppVersion: minimum,
            bundleURL: PluginPaths.installURL(id: id, version: "0.5.8"), state: state)
    }

    @Test("the catalog repairs an installed pack blocked by the old minimum app version")
    func blockedPackCanReceiveCompatibleRepublish() {
        let old = installed(id: "musicvideo", minimum: "1.5.8")
        let replacement = catalogEntry(id: old.id, checksum: String(repeating: "b", count: 64))
        #expect(old.incompatibility == .requiresAppVersion("1.5.8"))
        #expect(PluginUpdateCenter.automaticUpdate(for: old, liveVersion: nil, catalog: [replacement],
            appVersion: "0.5.8", matches: { _ in false }) == replacement)
    }

    @MainActor
    @Test("same-version downloads depend on the verified archive receipt, including after a failed activation")
    func archiveReceiptControlsReinstall() throws {
        let fm = FileManager.default
        let id = "ngvtest-" + UUID().uuidString.lowercased()
        let live = installed(id: id)
        let first = catalogEntry(id: id, checksum: String(repeating: "a", count: 64))
        let replacement = catalogEntry(id: id, checksum: String(repeating: "b", count: 64))
        let source = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: source); try? fm.removeItem(at: PluginPaths.versionDirectory(id: id)) }
        let payload = source.appendingPathComponent("payload")
        try Data("original".utf8).write(to: payload)
        let original = try PluginInstaller.localBundleFingerprint(source)
        func update(_ entry: PluginCatalog.Entry) -> PluginCatalog.Entry? {
            PluginUpdateCenter.automaticUpdate(for: live, liveVersion: live.version, catalog: [entry], appVersion: "0.5.8")
        }

        try PluginInstaller.commitValidatedBundle(source, id: id, version: live.version, expectedTree: original)
        #expect(update(first) == first)
        try PluginInstaller.commitValidatedBundle(source, id: id, version: live.version,
            expectedTree: original, archiveSHA256: first.sha256)
        #expect(try PluginInstaller.localBundleFingerprint(live.bundleURL) == original)
        #expect(update(first) == nil)
        #expect(update(catalogEntry(id: id, checksum: first.sha256.uppercased())) == nil)
        #expect(update(replacement) == replacement)

        try Data("replacement".utf8).write(to: payload)
        let changed = try PluginInstaller.localBundleFingerprint(source)
        #expect(throws: PluginInstaller.InstallError.self) {
            _ = try PluginInstaller.commitValidatedBundle(source, id: id, version: live.version,
                expectedTree: changed, archiveSHA256: replacement.sha256, activate: { _ in
                    throw PluginInstaller.InstallError.gate(.malformedMetadata("load failed"))
                })
        }
        #expect(try PluginInstaller.localBundleFingerprint(live.bundleURL) == original)
        #expect(update(first) == nil)
        #expect(update(replacement) == replacement)
    }

    @MainActor
    @Test("a resident replacement leaves the loaded path intact until restart, even for an identical binding")
    func republishedResidentPackRequiresRestart() throws {
        let fm = FileManager.default
        let id = "ngvtest-" + UUID().uuidString.lowercased()
        let live = installed(id: id)
        let entry = catalogEntry(id: id, checksum: String(repeating: "c", count: 64))
        let source = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: source); try? fm.removeItem(at: PluginPaths.versionDirectory(id: id)) }
        let original = try PluginInstaller.localBundleFingerprint(source)
        try PluginInstaller.commitValidatedBundle(source, id: id, version: live.version, expectedTree: original)
        try Data("replacement".utf8).write(to: source.appendingPathComponent("payload"))
        let changed = try PluginInstaller.localBundleFingerprint(source)
        try PluginInstaller.commitValidatedBundle(source, id: id, version: live.version,
            expectedTree: changed, archiveSHA256: entry.sha256, residentVersion: live.version)
        let pending = try #require(PluginPaths.installedBundle(id: id, version: live.version))
        #expect(try PluginInstaller.localBundleFingerprint(live.bundleURL) == original)
        #expect(try PluginInstaller.localBundleFingerprint(pending) == changed)
        #expect(PluginPaths.matchesCatalog(entry))
        let replacement = pending.path != live.bundleURL.path
        #expect(PluginLoader.residentDecision(diskVersion: live.version, residentVersion: live.version,
            didRegister: true, replacement: replacement) == .updatePendingRestart)
        let current = binding(id: id, version: live.version, schema: live.projectSchema)
        #expect(PluginUpdateCenter.activationRequirement(live: current, target: current,
            replacementPending: replacement) == .restart)
        try PluginInstaller.placeBundle(pending, at: live.bundleURL) {}
        #expect(try PluginInstaller.localBundleFingerprint(live.bundleURL) == changed)
        #expect(PluginPaths.installedBundle(id: id, version: live.version)?.path == live.bundleURL.path)
        #expect(PluginPaths.matchesCatalog(entry))
    }

    @Test("new project cannot use stale resident code")
    func staleResidentVersionRequiresRestart() {
        let old = binding(version: "0.0.5", schema: "musicvideo/legacy")
        let current = binding(version: "0.0.6", schema: "musicvideo/1.0.0")

        #expect(
            PluginUpdateCenter.activationRequirement(
                live: old,
                target: current
            ) == .restart
        )
    }

    @Test("fresh process may load the selected current version")
    func noResidentVersionMayLoad() {
        let current = binding(version: "0.0.6", schema: "musicvideo/1.0.0")
        #expect(
            PluginUpdateCenter.activationRequirement(
                live: nil,
                target: current
            ) == .load
        )
    }

    @Test("exact current binding is ready")
    func exactResidentVersionIsReady() {
        let current = binding(version: "0.0.6", schema: "musicvideo/1.0.0")
        #expect(
            PluginUpdateCenter.activationRequirement(
                live: current,
                target: current
            ) == .ready
        )
    }

    @Test("startup defaults to the newest installed compatible version")
    func startupDefaultsToNewestVersion() {
        #expect(
            PluginLoader.startupVersion(
                available: ["0.0.5", "0.0.6"],
                requested: nil
            ) == "0.0.6"
        )
    }

    @Test("a checked catalog never downgrades a newer usable local pack")
    func checkedCatalogKeepsNewerInstalledVersion() {
        #expect(PluginUpdateCenter.prefersInstalledVersion("0.6.0", catalogVersion: "0.5.8"))
        #expect(PluginUpdateCenter.prefersInstalledVersion("0.6.0", catalogVersion: nil))
        #expect(!PluginUpdateCenter.prefersInstalledVersion("0.5.8", catalogVersion: "0.6.0"))
        #expect(!PluginUpdateCenter.prefersInstalledVersion("0.6.0", catalogVersion: "0.6.0"))
        #expect(!PluginUpdateCenter.prefersInstalledVersion("invalid", catalogVersion: "0.5.8"))
        #expect(!PluginUpdateCenter.prefersInstalledVersion("0.6.0", catalogVersion: "invalid"))
    }

    @Test("an explicit project version wins only while it remains available")
    func startupHonorsValidPinAndFallsBackFromInvalidPin() {
        #expect(
            PluginLoader.startupVersion(
                available: ["0.0.5", "0.0.6"],
                requested: "0.0.5"
            ) == "0.0.5"
        )
        #expect(
            PluginLoader.startupVersion(
                available: ["0.0.5"],
                requested: "0.0.6"
            ) == "0.0.5"
        )
    }

    @Test("an update loaded in-process does not request a restart")
    func liveInstallClearsRestartAttention() {
        #expect(
            PluginUpdateCenter.attention(after: .loaded) == nil
        )
        #expect(
            PluginUpdateCenter.attention(
                after: .updatePendingRestart
            ) == .restartRequired
        )
    }

    @Test("global restart state does not offer an already-current project an upgrade")
    func projectAttentionRequiresDifferentTarget() {
        let current = binding(
            version: "0.0.6",
            schema: "musicvideo/1.0.0"
        )
        #expect(
            PluginUpdateCenter.projectAttention(
                global: .restartRequired,
                target: current,
                current: current
            ) == nil
        )
    }

    @Test("restart requires one complete installed target")
    func restartPlanRejectsMissingState() {
        let current = binding(
            version: "0.0.6",
            schema: "musicvideo/1.0.0"
        )
        #expect(throws: PluginUpdateCenter.RestartFailure.noInstalledUpdate) {
            try PluginUpdateCenter.validatedRestartTargets([]) { _ in true }
        }
        #expect(throws: PluginUpdateCenter.RestartFailure.targetMissing(current)) {
            try PluginUpdateCenter.validatedRestartTargets([current]) { _ in false }
        }
        let documentary = binding(
            id: "documentary",
            version: "0.1.0",
            schema: "documentary/1.0.0"
        )
        #expect(throws: PluginUpdateCenter.RestartFailure.targetMissing(current)) {
            try PluginUpdateCenter.validatedRestartTargets(
                [current, documentary]
            ) {
                $0 == documentary
            }
        }
    }

    @Test("restart accepts the exact installed target")
    func restartPlanUsesInstalledTarget() throws {
        let musicvideo = binding(
            version: "0.0.6",
            schema: "musicvideo/1.0.0"
        )
        let documentary = binding(
            id: "documentary",
            version: "0.1.0",
            schema: "documentary/1.0.0"
        )
        let installed = [musicvideo, documentary]
        let targets = try PluginUpdateCenter.validatedRestartTargets(
            [musicvideo, documentary]
        ) {
            installed.contains($0)
        }
        #expect(targets == [documentary, musicvideo])
    }
}
