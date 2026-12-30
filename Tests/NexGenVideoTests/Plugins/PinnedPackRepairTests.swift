import Foundation
import NexGenEngine
import Testing

@testable import NexGenVideo

@Suite("A project whose pinned pack can't run")
struct PinnedPackRepairTests {
    private func entry(_ version: String, schema: String = "documentary/1.0.0", migratesFrom: [String] = [],
                       contract: Int = EngineContract.current) -> PluginCatalog.Entry {
        PluginCatalog.Entry(id: "documentary", displayName: "Documentary", tagline: "", headline: nil, benefit: nil,
            version: version, projectSchema: schema, migratesFrom: migratesFrom, minAppVersion: "0.1.0", engineContract: contract,
            url: URL(string: "https://example.com/pack-\(version).zip")!, sha256: "x")
    }

    private func pinned(_ version: String = "1.0.0") throws -> ProjectPackBinding {
        try #require(ProjectPackBinding(id: "documentary", version: version, projectSchema: "documentary/1.0.0"))
    }

    @Test("the pinned version is reinstalled even when a newer one exists")
    func keepsPin() throws {
        let same = entry("1.0.0")
        #expect(ProjectPackMigration.repair(for: try pinned(), catalog: [entry("1.2.0"), same], appVersion: "1.0.0") == .reinstall(same))
    }

    @Test("without a runnable pinned version the newest one that takes the project over is offered")
    func offersUpgrade() throws {
        let newest = entry("2.0.0", schema: "documentary/2.0.0", migratesFrom: ["documentary/1.0.0"])
        let catalog = [entry("1.0.0", contract: EngineContract.minimumCompatible - 1), entry("1.1.0"), newest,
                       entry("3.0.0", schema: "documentary/3.0.0"), entry("0.9.0")]
        #expect(ProjectPackMigration.repair(for: try pinned(), catalog: catalog, appVersion: "1.0.0") == .upgrade(newest))
    }

    @Test("a pack that can't take the project over is never offered")
    func offersNothingUnusable() throws {
        #expect(ProjectPackMigration.repair(for: try pinned(), catalog: [entry("2.0.0", schema: "documentary/2.0.0"), entry("0.9.0")],
            appVersion: "1.0.0") == .unavailable)
        let production = try #require(ProjectPackBinding(id: "musicvideo", version: "1.0.0", projectSchema: HostWorkflowKey.musicvideoV2Schema))
        let newer = PluginCatalog.Entry(id: "musicvideo", displayName: "Music Video", tagline: "", headline: nil, benefit: nil,
            version: "1.1.0", projectSchema: HostWorkflowKey.musicvideoV2Schema, minAppVersion: "0.1.0",
            engineContract: EngineContract.current, url: URL(string: "https://example.com/mv.zip")!, sha256: "x")
        #expect(ProjectPackMigration.repair(for: production, catalog: [newer], appVersion: "1.0.0") == .unavailable)
    }

    @MainActor
    @Test("the user hears what the project can do, not to update a pinned pack")
    func adviceFitsAPinnedProject() throws {
        let outdated = PluginIncompatibility.requiresEngineContract(pack: 1, app: EngineContract.current)
        let reason = ProjectPackGate.pinnedReason(outdated, binding: try pinned())
        #expect(reason.contains("1.0.0") && reason.contains("doesn't run in this version of NexGenVideo"))
        #expect(!reason.localizedCaseInsensitiveContains("update the pack"))
        let suggestion = PackUnavailableError(packID: "documentary", detail: reason).recoverySuggestion ?? ""
        #expect(!suggestion.localizedCaseInsensitiveContains("update the pack"))

        func advice(_ incompatibility: PluginIncompatibility?, offline: Bool = false) throws -> String {
            AppState.unavailablePackAdvice(try pinned(), packName: "Documentary", incompatibility: incompatibility, offline: offline)
        }
        #expect(try advice(outdated).contains("version it was last saved with"))
        #expect(try advice(.requiresAppVersion("9.0.0")).contains("Update NexGenVideo"))
        #expect(try advice(nil, offline: true).contains("Reconnect"))
        #expect(try advice(nil).contains("Documentary 1.0.0"))
    }

    // MARK: - Same version from another build

    /// A minimal signed 64-bit Mach-O: one `__LINKEDIT` segment that ends with the signature.
    private func executable(code: String, signature: String) -> Data {
        func word(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        func long(_ value: Int) -> Data { withUnsafeBytes(of: UInt64(value).littleEndian) { Data($0) } }
        let body = Data(code.utf8), seal = Data(signature.utf8)
        let start = 32 + 72 + 16 + body.count
        let parts: [Data] = [
            word(0xFEED_FACF), word(0), word(0), word(6), word(2), word(72 + 16), word(0), word(0),
            word(0x19), word(72), Data("__LINKEDIT".utf8), Data(count: 6),
            long(0), long(body.count + seal.count), long(start - body.count), long(body.count + seal.count),
            word(0), word(0), word(0), word(0),
            word(0x1D), word(16), word(start), word(seal.count),
            body, seal,
        ]
        return parts.reduce(into: Data()) { $0.append($1) }
    }

    private func bundle(in root: URL, code: String, signature: String, resource: String = "art") throws -> URL {
        let bundle = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        for name in ["MacOS", "_CodeSignature", "Resources"] {
            try FileManager.default.createDirectory(at: contents.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try executable(code: code, signature: signature).write(to: contents.appendingPathComponent("MacOS/Pack"))
        try Data(signature.utf8).write(to: contents.appendingPathComponent("_CodeSignature/CodeResources"))
        try Data(resource.utf8).write(to: contents.appendingPathComponent("Resources/art"))
        return bundle
    }

    @MainActor
    @Test("the same pack version signed again counts as the same contents")
    func ignoresOnlyTheSignature() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("repack-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let installed = try bundle(in: root, code: "code", signature: "signed on Monday")
        let rebuilt = try bundle(in: root, code: "code", signature: "signed again on Tuesday")
        #expect(try PluginInstaller.localBundleFingerprint(installed) != PluginInstaller.localBundleFingerprint(rebuilt))
        let expected = try PluginInstaller.contentFingerprint(installed)
        #expect(try PluginInstaller.contentFingerprint(rebuilt) == expected)
        let otherCode = try bundle(in: root, code: "edit", signature: "signed on Monday")
        #expect(try PluginInstaller.contentFingerprint(otherCode) != expected)
        let otherResource = try bundle(in: root, code: "code", signature: "signed on Monday", resource: "new art")
        #expect(try PluginInstaller.contentFingerprint(otherResource) != expected)
    }

    @Test("a file that isn't a signed executable is compared whole")
    func comparesOtherFilesWhole() {
        #expect(PluginInstaller.unsignedCode(Data("text".utf8)) == nil)
        #expect(PluginInstaller.unsignedCode(Data()) == nil)
        #expect(PluginInstaller.unsignedCode(executable(code: "code", signature: "seal").dropLast()) == nil)
    }
}
