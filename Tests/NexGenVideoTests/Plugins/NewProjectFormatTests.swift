import Foundation
import MusicvideoPlugin
import NexGenEngine
import Testing

@testable import NexGenVideo

@Suite("New project formats")
struct NewProjectFormatTests {
    private func entry(
        _ id: String, version: String = "0.5.8", minimum: String = "1.5.8", contract: Int? = nil
    ) -> PluginCatalog.Entry {
        PluginCatalog.Entry(
            id: id, displayName: "Catalog \(id)", tagline: "Workflow", version: version,
            minAppVersion: minimum, engineContract: contract,
            url: URL(string: "https://example.com/\(id)-\(version).zip")!, sha256: "abc"
        )
    }

    @Test func catalogOnlyOffersNewestCompatibleVersionForEachID() {
        let music = entry("musicvideo", version: "0.6.0", contract: EngineContract.current)
        let trailer = entry("trailer", contract: EngineContract.current)
        let choices = NewProjectFormat.options(loaded: [], catalog: [
            trailer, entry("musicvideo", version: "0.4.0"), music,
            entry("musicvideo", version: "0.7.0", contract: EngineContract.current + 1)
        ], appVersion: "1.6.0")
        #expect(choices == [.generic, .catalog(music), .catalog(trailer)])
        #expect(choices.map(\.id) == [nil, "musicvideo", "trailer"])
    }

    private struct LegacyMusicVideo: Pack {
        let name = "musicvideo"
        let version = "0.5.8"
        let manifest = MusicvideoPack().manifest
        let starters: [PackStarter] = []
        func register(_ registry: EngineRegistry) {}
    }

    @MainActor
    @Test func unsupportedMusicVideoCannotBeOfferedOrFetched() async throws {
        let old = entry("musicvideo")
        let trailer = entry("trailer")
        let blocked = [old, entry("musicvideo", version: "0.5.9", contract: EngineContract.current),
                       entry("musicvideo", version: "0.6.0"),
                       entry("musicvideo", version: "0.6.0", contract: 11)]
        #expect(NewProjectFormat.options(loaded: [], catalog: [old], appVersion: "1.6.0") == [.generic])
        let choices = NewProjectFormat.options(loaded: [InstalledPack(LegacyMusicVideo())],
            catalog: blocked + [trailer], appVersion: "1.6.0")
        #expect(choices == [.generic, .catalog(trailer)])
        for candidate in blocked {
            #expect(PluginManager.installableEntry(candidate, appVersion: "1.6.0") == nil)
            do {
                try await PluginInstaller.install(candidate, appVersion: "1.6.0") { _ in
                    Issue.record("An unsupported catalog entry reached the downloader")
                    return Data()
                }
                Issue.record("An unsupported pack was installed")
            } catch PluginInstaller.InstallError.gate(let reason) {
                #expect(!reason.reason.isEmpty)
            }
        }
    }

    @Test func loadedPackWinsWithoutHidingOtherCatalogIDs() {
        let loaded = InstalledPack(MusicvideoPack())
        let trailer = entry("trailer")
        let choices = NewProjectFormat.options(
            loaded: [loaded], catalog: [entry("musicvideo", version: "0.7.0", contract: EngineContract.current), trailer], appVersion: "1.6.0"
        )
        #expect(choices == [.generic, .loaded(loaded), .catalog(trailer)])
    }

    @MainActor
    @Test func rejectedInstallationDoesNotHideCompatibleDownload() throws {
        let id = "stale-format"
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).ngvpack")
        let contents = bundle.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let plist: [String: Any] = [
            PluginBundleInfo.Key.id: id, PluginBundleInfo.Key.version: "0.6.0",
            PluginBundleInfo.Key.minAppVersion: "1.8.0", PluginBundleInfo.Key.engineContract: EngineContract.current,
            PluginBundleInfo.Key.principalClass: "StalePackEntry"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        let rejected = PluginLoader.load(at: bundle, appVersion: "1.6.0", host: .adhocOrUnsigned)
        #expect(rejected.incompatibility == .requiresAppVersion("1.8.0"))
        let compatible = entry(id)
        let choices = NewProjectFormat.options(
            loaded: InstalledPack.all.filter { $0.id == id },
            catalog: [entry(id, version: rejected.version, minimum: rejected.minAppVersion), compatible],
            appVersion: "1.6.0"
        )
        #expect(choices == [.generic, .catalog(compatible)])
    }

    @Test func incompatibleCatalogEntriesAreOmitted() throws {
        let catalog = try PluginCatalogService.decode(Data("""
        {"plugins":[{"id":"future","displayName":"Future","tagline":"Workflow","version":"1.0.0",
        "minAppVersion":"1.5.0","engineContract":\(EngineContract.current + 1),
        "url":"https://example.com/future.zip","sha256":"abc"}]}
        """.utf8))
        let choices = NewProjectFormat.options(loaded: [], catalog: catalog.plugins + [
            entry("old", contract: EngineContract.minimumCompatible - 1),
            entry("new", minimum: "1.6.1")
        ], appVersion: "1.6.0")
        #expect(choices == [.generic])
    }

    @Test func offlineKeepsGenericAndLoadedPacks() {
        let loaded = InstalledPack(MusicvideoPack())
        #expect(NewProjectFormat.options(loaded: [loaded], catalog: nil, appVersion: "1.6.0") == [.generic, .loaded(loaded)])
        #expect(NewProjectFormat.options(loaded: [], catalog: nil, appVersion: "1.6.0") == [.generic])
    }
}
