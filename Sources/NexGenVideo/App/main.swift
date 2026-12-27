import AppKit

let nativeReaderStatus = NGVRunNativeAXReaderIfRequested(nil)
if nativeReaderStatus >= 0 { exit(nativeReaderStatus) }

Log.bootstrap()
let app = NexGenVideoApplication.shared
precondition(app is NexGenVideoApplication)
AppResourceSelfTest.runIfRequested()
AppTerminationSelfTest.runIfRequested()
ChatHangReplay.runIfRequested()
HangDiagnosticReplay.runIfRequested()
SettingsOwnerAcceptance.runIfRequested()
SmartSearchOwnerAcceptance.runIfRequested()
WorkspaceUIAcceptance.runIfRequested()
GenerationBatchReviewSelfTest.runIfRequested()
AppRelaunchSelfTest.recordBootIfRequested()

// CI-only exact-file analysis through the real app and private digest-pinned fixture.
ExampleAudioAnalysisSelfTest.runIfRequested()
GenerationBatchRecoverySelfTest.runIfRequested()

// CI-only pack load self-test. No-op unless NGV_SELFTEST_PACK is set; when set, loads that pack with
// the real binary + Frameworks and exits before any UI — reproduces + guards the load-time cast.
PackSelfTest.runIfRequested()

Telemetry.start()
BundledFonts.register()
ModelCatalog.shared.configure()
ModelCatalog.shared.load(entries: ModelCatalog.launchEntries)
// Then refresh from the hosted catalog (models + ranking cards without an app release); the
// registries above are the offline fallback and first-run seed.
Task { @MainActor in await RemoteCatalog.refresh() }

// Models that only exist once a provider is activated: MCP providers (Higgsfield/OpenArt — no static
// registry, discovered on sign-in, #163) and the direct-API providers (Google images #212, Runway's
// Aleph line #223 — the registry's curated caps intersected with what the key really exposes).
// Layered onto the catalog; re-runs on every activation change.
CatalogDiscovery.pinnedFalEndpointIDs = {
    await ModelCatalog.shared.currentIndex(activation: .current())
    return ModelPreferences.shared.pinnedFalEndpointIDs
}
CatalogDiscovery.start()

// Load installed format packs before any UI reads the catalog. Packs ship as
// signed `.ngvpack` bundles outside the DMG; incompatible/unsigned ones surface
// in the picker with a reason instead of loading (never a crash).
PluginLoader.loadInstalled()
PluginUpdateCenter.shared.refreshInstalledAttention()

// Stage compatible pack updates without changing any open project's pinned version.
Task { @MainActor in await PluginAutoUpdate.run() }

// Shorten the default tooltip delay from 2s to 0.01s.
UserDefaults.standard.set(10, forKey: "NSInitialToolTipDelay")

let delegate = AppDelegate()
app.delegate = delegate
app.mainMenu = MainMenuBuilder.buildMenu()
app.run()
