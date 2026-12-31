import Foundation
import MusicvideoPlugin
import NexGenEngine
import Testing

@testable import NexGenVideo

@Suite("New project formats")
struct NewProjectFormatTests {
    private func entry(
        _ id: String, version: String = "0.5.8", minimum: String = "0.7.8", contract: Int? = EngineContract.current
    ) -> PluginCatalog.Entry {
        PluginCatalog.Entry(
            id: id, displayName: "Catalog \(id)", tagline: "Workflow", version: version,
            projectSchema: "\(id)/1.0.0", minAppVersion: minimum, engineContract: contract,
            url: URL(string: "https://example.com/\(id)-\(version).zip")!, sha256: "abc"
        )
    }

    @Test func catalogOnlyOffersNewestCompatibleVersionForEachID() {
        let music = entry("musicvideo")
        let trailer = entry("trailer")
        let choices = NewProjectFormat.options(loaded: [], catalog: [
            trailer, entry("musicvideo", version: "0.4.0"), music,
            entry("musicvideo", version: "0.6.0", contract: EngineContract.current + 1)
        ], appVersion: "0.8.0")
        #expect(choices == [.generic, .catalog(music), .catalog(trailer)])
        #expect(choices.map(\.id) == [nil, "musicvideo", "trailer"])
    }

    @Test func hostNeverSelectsAPackBelowItsContract() throws {
        let catalog = try PluginCatalogService.decode(Data("""
        {"schema":"plugins/v2","plugins":[
        {"id":"musicvideo","displayName":"Music Video","tagline":"Workflow","version":"0.7.5","projectSchema":"musicvideo/3.0.0",
        "minAppVersion":"0.8.0","engineContract":\(EngineContract.current),"url":"https://example.com/musicvideo-0.7.5.ngvpack.zip","sha256":"abc"},
        {"id":"musicvideo","displayName":"Music Video","tagline":"Workflow","version":"0.7.6","projectSchema":"musicvideo/3.0.0",
        "minAppVersion":"0.8.0","engineContract":\(EngineContract.minimumCompatible - 1),"url":"https://example.com/musicvideo-0.7.6.ngvpack.zip","sha256":"abc"}]}
        """.utf8)).plugins
        #expect(PluginManager.selectCompatiblePerPack(catalog, appVersion: "0.8.0").map(\.version) == ["0.7.5"])
    }

    /// The live catalog of 27 December 2026: newer packs for an older contract, and older ones that state none.
    @Test func aCatalogWithoutAFittingPackSaysSo() {
        let catalog = [
            entry("musicvideo", version: "0.7.2", minimum: "0.8.0", contract: EngineContract.minimumCompatible - 1),
            entry("musicvideo", version: "0.6.0", minimum: "0.8.0", contract: nil),
        ]
        #expect(NewProjectFormat.options(loaded: [], catalog: catalog, appVersion: "0.8.0") == [.generic])
        #expect(NewProjectFormat.namesWithoutCompatiblePack(loaded: [], catalog: catalog, appVersion: "0.8.0")
            == ["Catalog musicvideo"])
        #expect(NewProjectFormat.missingPackReason(loaded: [], catalog: catalog, appVersion: "0.8.0")
            == "No Catalog musicvideo pack fits this version of NexGenVideo.")
        if case .unavailable(let reason) = PluginManager.catalogStatus(entry: catalog[1], appVersion: "0.8.0") {
            #expect(reason == "No version fits this version of NexGenVideo yet.")
        } else { Issue.record("a pack without a stated contract must not be offered") }
        let loaded = [InstalledPack(MusicvideoPack())]
        #expect(NewProjectFormat.namesWithoutCompatiblePack(loaded: loaded, catalog: catalog, appVersion: "0.8.0").isEmpty)
        #expect(NewProjectFormat.namesWithoutCompatiblePack(
            loaded: [], catalog: catalog + [entry("musicvideo", version: "0.7.5", minimum: "0.8.0")], appVersion: "0.8.0"
        ).isEmpty)
    }

    @Test func loadedPackWinsWithoutHidingOtherCatalogIDs() {
        let loaded = InstalledPack(MusicvideoPack())
        let trailer = entry("trailer")
        let choices = NewProjectFormat.options(
            loaded: [loaded], catalog: [entry("musicvideo", version: "0.7.0"), trailer], appVersion: "0.8.0"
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
            PluginBundleInfo.Key.projectSchema: "\(id)/1.0.0",
            PluginBundleInfo.Key.minAppVersion: "1.8.0", PluginBundleInfo.Key.engineContract: EngineContract.current,
            PluginBundleInfo.Key.principalClass: "StalePackEntry"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        let rejected = PluginLoader.load(at: bundle, appVersion: "0.8.0", host: .adhocOrUnsigned)
        #expect(rejected.incompatibility == .requiresAppVersion("1.8.0"))
        let compatible = entry(id)
        let choices = NewProjectFormat.options(
            loaded: InstalledPack.all.filter { $0.id == id },
            catalog: [entry(id, version: rejected.version, minimum: rejected.minAppVersion), compatible],
            appVersion: "0.8.0"
        )
        #expect(choices == [.generic, .catalog(compatible)])
    }

    @Test func incompatibleCatalogEntriesAreOmitted() throws {
        let catalog = try PluginCatalogService.decode(Data("""
        {"plugins":[{"id":"future","displayName":"Future","tagline":"Workflow","version":"1.0.0",
        "minAppVersion":"0.7.0","engineContract":\(EngineContract.current + 1),
        "url":"https://example.com/future.zip","sha256":"abc"}]}
        """.utf8))
        let choices = NewProjectFormat.options(loaded: [], catalog: catalog.plugins + [
            entry("old", contract: EngineContract.minimumCompatible - 1),
            entry("new", minimum: "0.8.1")
        ], appVersion: "0.8.0")
        #expect(choices == [.generic])
    }

    @Test func catalogPacksFollowTheirNamesLikeTheGallery() throws {
        let catalog = try PluginCatalogService.decode(Data("""
        {"schema":"plugins/v2","plugins":[
        {"id":"a-pack","displayName":"Trailer","tagline":"Cut a trailer","benefit":"","version":"1.0.0","projectSchema":"a-pack/1.0.0",
        "minAppVersion":"0.7.0","engineContract":\(EngineContract.current),"url":"https://example.com/a.zip","sha256":"abc"},
        {"id":"b-pack","displayName":"documentary","tagline":"Plan interviews","benefit":"Finds the story","version":"1.0.0","projectSchema":"b-pack/1.0.0",
        "minAppVersion":"0.7.0","engineContract":\(EngineContract.current),"url":"https://example.com/b.zip","sha256":"abc"}]}
        """.utf8)).plugins
        #expect(catalog.map { $0.benefit } == [nil, "Finds the story"])
        #expect(NewProjectFormat.options(loaded: [], catalog: catalog, appVersion: "0.8.0").map { $0.id } == [nil, "b-pack", "a-pack"])
    }

    @Test func offlineKeepsLoadedPacksAndOffersTheLocalInstall() {
        let loaded = InstalledPack(MusicvideoPack())
        #expect(NewProjectFormat.options(loaded: [loaded], catalog: [], appVersion: "0.8.0") == [.generic, .loaded(loaded)])
        #expect(NewProjectFormat.options(loaded: [], catalog: [], appVersion: "0.8.0") == [.generic])
        for packs in [[loaded], []] {
            #expect(NewProjectFormat.missingPackReason(loaded: packs, catalog: nil, appVersion: "0.8.0")
                == "The plugin library is unreachable.")
        }
    }

    @MainActor
    @Test func aPackTheLibraryCannotDeliverOffersTheLocalInstall() async {
        struct Refused: LocalizedError { var errorDescription: String? { "Download failed — HTTP 503." } }
        let offered = entry("undelivered-format")
        let failed = await PluginUpdateCenter().prepareNewProject(
            packID: offered.id, appVersion: "0.8.0", fetch: { .success(.init(plugins: [offered])) },
            install: { _ in throw Refused() })
        guard case .installFailed(name: "Catalog undelivered-format", reason: "Download failed — HTTP 503.") = failed else {
            Issue.record("a failed download must offer the local install, got \(failed)"); return
        }
        let unreachable = await PluginUpdateCenter().prepareNewProject(
            packID: offered.id, appVersion: "0.8.0", fetch: { .failure(Refused()) }, install: { _ in })
        guard case .installFailed(name: "undelivered-format", reason: "The plugin library is unreachable.") = unreachable else {
            Issue.record("an unreachable library must offer the local install, got \(unreachable)"); return
        }
    }
}
