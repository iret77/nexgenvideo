import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// #168: compatibility-based selection over a multi-version catalog — per pack id, pick the newest
/// version whose `minAppVersion ≤ app version`, so a new app gets the newest pack and an old app the
/// last pack that still supports it. Older versions stay published for older-app safety.
@Suite("Plugin version selection")
struct PluginVersionSelectionTests {
    private func entry(id: String, version: String, minApp: String) -> PluginCatalog.Entry {
        PluginCatalog.Entry(
            id: id, displayName: id, tagline: "", headline: nil, benefit: nil,
            version: version, projectSchema: "\(id)/1.0.0", minAppVersion: minApp, engineContract: EngineContract.current,
            url: URL(string: "https://ex.com/\(id)-\(version).zip")!, sha256: "x", badge: nil)
    }

    private func pick(_ catalog: [PluginCatalog.Entry], app: String?) -> [String: String] {
        var out: [String: String] = [:]
        for e in PluginManager.selectCompatiblePerPack(catalog, appVersion: app) { out[e.id] = e.version }
        return out
    }

    @Test("newest compatible version wins per pack")
    func newestCompatible() {
        let catalog = [
            entry(id: "mv", version: "1.0.0", minApp: "0.1.0"),
            entry(id: "mv", version: "1.2.0", minApp: "0.1.0"),
            entry(id: "mv", version: "1.1.0", minApp: "0.1.0"),
        ]
        #expect(pick(catalog, app: "0.5.0") == ["mv": "1.2.0"])
    }

    @Test("a newer pack that needs a newer app is skipped for the last compatible one")
    func skipsIncompatibleNewer() {
        let catalog = [
            entry(id: "mv", version: "1.0.0", minApp: "0.1.0"),
            entry(id: "mv", version: "2.0.0", minApp: "0.9.0"),  // needs a newer app
        ]
        // Old app → last compatible (1.0.0); new app → newest (2.0.0).
        #expect(pick(catalog, app: "0.5.0") == ["mv": "1.0.0"])
        #expect(pick(catalog, app: "0.9.0") == ["mv": "2.0.0"])
    }

    @Test("when nothing is compatible, the newest overall is kept (shown as unavailable)")
    func allIncompatibleKeepsNewest() {
        let catalog = [
            entry(id: "mv", version: "2.0.0", minApp: "0.9.0"),
            entry(id: "mv", version: "2.1.0", minApp: "1.0.0"),
        ]
        #expect(pick(catalog, app: "0.5.0") == ["mv": "2.1.0"])
        // And it renders unavailable, not available.
        let selected = PluginManager.selectCompatiblePerPack(catalog, appVersion: "0.5.0")
        if case .unavailable = PluginManager.catalogStatus(entry: selected[0], appVersion: "0.5.0") {} else {
            Issue.record("expected unavailable status for an incompatible pack")
        }
    }

    @Test("independent packs are selected independently")
    func multiplePacks() {
        let catalog = [
            entry(id: "mv", version: "1.0.0", minApp: "0.1.0"),
            entry(id: "mv", version: "1.1.0", minApp: "0.1.0"),
            entry(id: "doc", version: "3.0.0", minApp: "0.1.0"),
        ]
        #expect(pick(catalog, app: "0.5.0") == ["mv": "1.1.0", "doc": "3.0.0"])
    }

    @Test("an old entry without a project schema is outdated, not damaged")
    func schemalessEntryIsOutdated() throws {
        func schemaless(_ contract: String) throws -> PluginCatalog.Entry {
            let catalog = try PluginCatalogService.decode(Data("""
            {"plugins":[{"id":"mv","displayName":"MV","tagline":"t","version":"0.0.4","minAppVersion":"0.1.0",\(contract)
            "url":"https://ex.com/mv-0.0.4.zip","sha256":"x"}]}
            """.utf8))
            return try #require(catalog.plugins.first)
        }
        let old = try schemaless("")
        #expect(PluginManager.catalogIncompatibility(old, appVersion: "0.5.0")
            == .requiresEngineContract(pack: 0, app: EngineContract.current))
        let current = try schemaless("\"engineContract\":\(EngineContract.current),")
        #expect(PluginManager.catalogIncompatibility(current, appVersion: "0.5.0") == .malformedMetadata("invalid catalog entry"))
    }

    @MainActor
    @Test("a project pinned to a version gets that version or none")
    func pinnedVersionNeverFallsBack() async {
        let catalog = [
            entry(id: "mv", version: "1.0.0", minApp: "0.1.0"),
            entry(id: "mv", version: "1.2.0", minApp: "0.1.0"),
        ]
        let manager = PluginManager(services: .init(
            installed: { [] }, reload: { [] }, versions: { [] }, fetch: { .success(.init(plugins: catalog)) },
            install: { _ in }, uninstall: { _ in }, refreshAttention: {}, badge: { _ in nil }))
        await manager.refresh()
        #expect(AppState.entryToInstall(id: "mv", version: "1.0.0", upgrading: false, from: manager) == catalog[0])
        #expect(AppState.entryToInstall(id: "mv", version: "1.1.0", upgrading: false, from: manager) == nil)
    }
}
