import Foundation
import NexGenEngine
import Testing

@testable import NexGenVideo

/// The host↔pack binary contract gate. Only the host's explicit compatibility range may load.
@Suite("Loadable-pack engine contract")
struct PluginEngineContractTests {

    /// A well-formed pack plist; `contract` omitted entirely when nil (the in-the-wild case).
    private func info(contract: Int?, minApp: String = "0.1.0") -> PluginBundleInfo {
        var plist: [String: Any] = [
            PluginBundleInfo.Key.id: "musicvideo",
            PluginBundleInfo.Key.version: "0.0.4",
            PluginBundleInfo.Key.projectSchema: "musicvideo/1.0.0",
            PluginBundleInfo.Key.minAppVersion: minApp,
            PluginBundleInfo.Key.principalClass: "MusicvideoPackEntry",
            PluginBundleInfo.Key.displayName: "Music Video",
            PluginBundleInfo.Key.tagline: "tag",
        ]
        if let contract { plist[PluginBundleInfo.Key.engineContract] = contract }
        return PluginBundleInfo(plist: plist)
    }

    @Test func matchingContractPasses() {
        #expect(info(contract: EngineContract.current).engineContract == EngineContract.current)
        #expect(PluginGate.evaluate(info: info(contract: EngineContract.current), appVersion: "0.4.1") == nil)
    }

    @Test func productionPlanningSymbolsRequireTheNewHostWithoutDroppingOlderPacks() {
        #expect(PluginGate.contractCheck(packContract: 12, engine: 11, minimumCompatible: 2)
                == .requiresEngineContract(pack: 12, app: 11))
        #expect(PluginGate.contractCheck(packContract: 11, engine: 12, minimumCompatible: 2) == nil)
        #expect(PluginGate.contractCheck(packContract: 2, engine: 12, minimumCompatible: 2) == nil)
        #expect(PluginGate.contractCheck(packContract: 1, engine: 12, minimumCompatible: 2)
                == .requiresEngineContract(pack: 1, app: 12))
    }

    @Test func differingContractIsIncompatible() {
        for packContract in [
            EngineContract.minimumCompatible - 1,
            EngineContract.current + 1,
            EngineContract.current + 7,
        ] {
            let blocked = PluginGate.evaluate(info: info(contract: packContract), appVersion: "0.4.1")
            #expect(blocked == .requiresEngineContract(pack: packContract, app: EngineContract.current))
        }
    }

    @Test func explicitlyCompatibleOlderContractPassesOnNewHost() {
        #expect(
            PluginGate.contractCheck(
                packContract: 3,
                engine: 4,
                minimumCompatible: 2
            ) == nil
        )
        #expect(
            PluginGate.contractCheck(
                packContract: 4,
                engine: 3,
                minimumCompatible: 2
            ) == .requiresEngineContract(pack: 4, app: 3)
        )
    }

    /// Every pack shipped before the check exists carries no `NGVEngineContract` — it reads as 0 and
    /// is refused. This is the exact binary that crashed the app on open.
    @Test func absentContractReadsAsPreContractAndIsRefused() {
        #expect(info(contract: nil).engineContract == 0)
        #expect(PluginGate.evaluate(info: info(contract: nil), appVersion: "0.4.1")
                == .requiresEngineContract(pack: 0, app: EngineContract.current))
    }

    /// A non-integer stamp is not "close enough" — it reads as pre-contract, never as a match.
    @Test func unparseableContractReadsAsPreContract() {
        let plist: [String: Any] = [
            PluginBundleInfo.Key.engineContract: "2",
            PluginBundleInfo.Key.pipelineContractVersion: "1",
        ]
        let info = PluginBundleInfo(plist: plist)
        #expect(info.engineContract == 0)
        #expect(info.pipelineContractVersion == 0)
    }

    @Test func booleanContractMarkersAreNotIntegers() {
        let info = PluginBundleInfo(plist: [
            PluginBundleInfo.Key.engineContract: true,
            PluginBundleInfo.Key.pipelineContractVersion: true,
        ])
        #expect(info.engineContract == 0)
        #expect(info.pipelineContractVersion == 0)
    }

    @Test func contractCheckIsPure() {
        #expect(PluginGate.contractCheck(
            packContract: 3,
            engine: 3,
            minimumCompatible: 2
        ) == nil)
        #expect(PluginGate.contractCheck(
            packContract: 1,
            engine: 3,
            minimumCompatible: 2
        )
                == .requiresEngineContract(pack: 1, app: 3))
    }

    /// A too-old app reports the version it needs, not the contract mismatch that follows from it.
    @Test func versionReasonWinsOverContract() {
        #expect(PluginGate.evaluate(info: info(contract: 0, minApp: "9.9.9"), appVersion: "0.4.1")
                == .requiresAppVersion("9.9.9"))
    }

    /// The first published packs declare no project schema and later ones a "legacy" source. They are outdated, not damaged.
    @Test func publishedPacksOfOtherContractsAreOutdatedNotDamaged() {
        func published(contract: Int?, schema: String?, migratesFrom: [String]?, minApp: String) -> PluginBundleInfo {
            var plist: [String: Any] = [
                PluginBundleInfo.Key.id: "musicvideo",
                PluginBundleInfo.Key.version: "0.0.4",
                PluginBundleInfo.Key.minAppVersion: minApp,
                PluginBundleInfo.Key.principalClass: "MusicvideoPackEntry",
            ]
            plist[PluginBundleInfo.Key.engineContract] = contract
            plist[PluginBundleInfo.Key.projectSchema] = schema
            plist[PluginBundleInfo.Key.migratesFrom] = migratesFrom
            return PluginBundleInfo(plist: plist)
        }
        for contract in [nil, 2] {
            #expect(PluginGate.evaluate(
                info: published(contract: contract, schema: nil, migratesFrom: nil, minApp: "0.1.0"), appVersion: "0.8.0")
                == .requiresEngineContract(pack: contract ?? 0, app: EngineContract.current))
        }
        let sources = ["musicvideo/legacy", "musicvideo/1.0.0", "musicvideo/2.0.0"]
        #expect(PluginGate.evaluate(
            info: published(contract: 13, schema: "musicvideo/3.0.0", migratesFrom: sources, minApp: "0.8.0"), appVersion: "0.8.0")
            == .requiresEngineContract(pack: 13, app: EngineContract.current))
        #expect(PluginGate.evaluate(
            info: published(contract: 9, schema: "musicvideo/2.0.0", migratesFrom: Array(sources.prefix(2)), minApp: "1.5.0"),
            appVersion: "0.8.0") == .requiresAppVersion("1.5.0"))
    }

    @Test func reasonIsUserFacingAndActionable() {
        let reason = PluginIncompatibility.requiresEngineContract(pack: 0, app: 2).reason
        #expect(!reason.isEmpty)
        #expect(reason.localizedCaseInsensitiveContains("update"))
        #expect(reason.hasSuffix("."))
    }

    // MARK: - Info.plist round-trip

    /// A plist integer written the way `assemble_ngvpack.sh` writes it must read back as that Int.
    @Test func readsContractFromRealPlist() throws {
        let contents = FileManager.default.temporaryDirectory
            .appendingPathComponent("contract-\(UUID().uuidString).ngvpack/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: contents.deletingLastPathComponent()) }
        let plist: [String: Any] = [
            PluginBundleInfo.Key.id: "musicvideo",
            PluginBundleInfo.Key.version: "0.0.4",
            PluginBundleInfo.Key.projectSchema: "musicvideo/1.0.0",
            PluginBundleInfo.Key.minAppVersion: "0.1.0",
            PluginBundleInfo.Key.principalClass: "MusicvideoPackEntry",
            PluginBundleInfo.Key.engineContract: EngineContract.current,
            PluginBundleInfo.Key.pipelineContractVersion: 1,
            PluginBundleInfo.Key.resourceRoot: " MusicvideoPack ",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))

        let read = try #require(PluginBundleInfo(bundleURL: contents.deletingLastPathComponent()))
        #expect(read.engineContract == EngineContract.current)
        #expect(read.pipelineContractVersion == 1)
        #expect(read.resourceRoot == "MusicvideoPack")
        #expect(PluginGate.evaluate(info: read, appVersion: "0.4.1") == nil)
    }
}

/// Opening a project whose pack isn't live must be refused, not degraded to the generic workflow.
@MainActor
@Suite("Project format-pack open gate")
struct ProjectPackGateTests {

    private func record(id: String = "musicvideo", state: InstalledPluginRecord.State) -> InstalledPluginRecord {
        InstalledPluginRecord(
            id: id, displayName: id, tagline: "", headline: "", benefit: "",
            version: "0.0.4", projectSchema: "\(id)/1.0.0", migratesFrom: [],
            minAppVersion: "0.1.0",
            bundleURL: URL(fileURLWithPath: "/tmp/\(id).ngvpack"), state: state)
    }

    @Test func genericProjectNeedsNothing() {
        #expect(ProjectPackGate.requirement(packID: nil, isRegistered: false, record: nil) == .satisfied)
        #expect(ProjectPackGate.requirement(packID: "", isRegistered: false, record: nil) == .satisfied)
    }

    @Test func unreadableProjectSettingsFailClosed() throws {
        let project = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "pack-gate-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: project,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: project) }
        try Data("{not-json".utf8).write(
            to: project.appendingPathComponent("ngv.json")
        )

        #expect(ProjectPackGate.evaluate(projectURL: project) == .unreadable)

        let wrongType = try JSONSerialization.data(
            withJSONObject: ["activePlugin": 42]
        )
        try wrongType.write(
            to: project.appendingPathComponent("ngv.json"),
            options: .atomic
        )
        #expect(ProjectPackGate.evaluate(projectURL: project) == .unreadable)
    }

    @Test func registeredPackOpens() {
        #expect(ProjectPackGate.requirement(packID: "musicvideo", isRegistered: true, record: record(state: .loaded))
                == .satisfied)
    }

    @Test func trustedSessionDeclarationRejectsMissingOrMismatchedSettings() throws {
        let project = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "pack-declaration-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: project,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: project) }

        #expect(
            ProjectPackGate.evaluate(
                projectURL: project,
                declaredPack: "musicvideo"
            ) == .settingsMissing(expected: "musicvideo")
        )

        let settings = try JSONSerialization.data(
            withJSONObject: ["activePlugin": "other", "activePluginVersion": "1.0.0",
                             "activePluginProjectSchema": "other/1.0.0"]
        )
        try settings.write(
            to: project.appendingPathComponent("ngv.json")
        )
        #expect(
            ProjectPackGate.evaluate(
                projectURL: project,
                declaredPack: "musicvideo"
            ) == .inconsistent(
                expected: "musicvideo",
                resolved: "other"
            )
        )
    }

    @Test func notInstalledIsMissing() {
        #expect(ProjectPackGate.requirement(packID: "musicvideo", isRegistered: false, record: nil)
                == .missing(id: "musicvideo"))
    }

    /// The incident shape: the pack is installed but the contract gate refused it, so nothing is
    /// registered. The reason travels to the dialog instead of the project opening generic.
    @Test func gateBlockedPackReportsItsReason() {
        let blocked = PluginIncompatibility.requiresEngineContract(pack: 0, app: EngineContract.current)
        #expect(ProjectPackGate.requirement(
            packID: "musicvideo", isRegistered: false, record: record(state: .incompatible(blocked)))
                == .incompatible(id: "musicvideo", reason: blocked.reason))
    }

    @Test func stagedUpdateAsksForARestart() {
        let binding = ProjectPackBinding(
            id: "musicvideo",
            version: "0.0.4",
            projectSchema: "musicvideo/1.0.0"
        )!
        #expect(ProjectPackGate.requirement(
            packID: "musicvideo", isRegistered: false, record: record(state: .updatePendingRestart))
                == .needsRestart(binding))
        #expect(ProjectPackGate.requirement(
            packID: "musicvideo", isRegistered: true, record: record(state: .updatePendingRestart))
                == .needsRestart(binding))
    }

    /// Installed and gate-clean but absent from the registry (it never registered) — treat it as
    /// missing and offer the pack rather than opening a pack project without its pack.
    @Test func installedButUnregisteredIsMissing() {
        #expect(ProjectPackGate.requirement(packID: "musicvideo", isRegistered: false, record: record(state: .loaded))
                == .missing(id: "musicvideo"))
    }
}

/// The save backstop. `AppState` gates the Home window and the Open panel, but a Finder double-click
/// reaches the document directly — and that is the likely route for a project received from someone
/// else. Refusing the SAVE is what actually prevents the damage, whatever the route in.
@Suite("save is refused without the project's pack")
struct PackUnavailableErrorTests {

    @Test("the message names the pack and says nothing was written")
    func messageIsActionable() {
        let error = PackUnavailableError(packID: "musicvideo", detail: nil)
        let text = (error.errorDescription ?? "") + " " + (error.recoverySuggestion ?? "")
        #expect(text.contains("musicvideo"))
        #expect(text.contains("Settings"))
        // The user must know the package on disk is intact — otherwise the honest move looks risky.
        #expect(text.lowercased().contains("untouched"))
    }

    @Test("an installed-but-refused pack repeats the load gate's own reason")
    func incompatibleCarriesReason() {
        let reason = PluginIncompatibility.requiresEngineContract(pack: 1, app: 2).reason
        let error = PackUnavailableError(packID: "musicvideo", detail: reason)
        #expect(error.recoverySuggestion?.contains(reason) == true)
        // …and still tells them the saved version survived.
        #expect(error.recoverySuggestion?.lowercased().contains("untouched") == true)
    }

    @Test("unreadable format settings refuse save without touching the package")
    func unreadableSettingsAreActionable() {
        let error = ProjectFormatSettingsUnavailableError()
        let text = (error.errorDescription ?? "")
            + " "
            + (error.recoverySuggestion ?? "")
        #expect(text.contains("ngv.json"))
        #expect(text.lowercased().contains("untouched"))
    }

    @Test("an off-main save asks for a retry instead of claiming ngv.json is damaged")
    func offMainSaveMessageIsAccurate() {
        let error = ProjectSaveContextError()
        let text = (error.errorDescription ?? "")
            + " "
            + (error.recoverySuggestion ?? "")
        #expect(text.contains("Save again"))
        #expect(!text.contains("ngv.json"))
        #expect(text.lowercased().contains("untouched"))
    }
}
