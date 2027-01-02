import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

struct HostWorkflowKeyTests {
    @Test func theBindingMustMatchTheLoadedContract() throws {
        let valid = try #require(ProjectPackBinding(id: "musicvideo", version: "0.7.10", projectSchema: "musicvideo/3.0.0"))
        let key = try HostWorkflowKey.resolve(binding: valid, contract: resolved(version: "0.7.10", schema: "musicvideo/3.0.0"))
        #expect(key.packVersion == "0.7.10" && key.contractID == HostWorkflowKey.musicvideoV2Contract)
        for bad in [resolved(version: "0.7.11", schema: "musicvideo/3.0.0"), resolved(version: "0.7.10", schema: "musicvideo/2.0.0"),
                    resolved(version: "0.7.10", schema: "musicvideo/3.0.0", packID: "documentary")] {
            #expect(throws: (any Error).self) { try HostWorkflowKey.resolve(binding: valid, contract: bad) }
        }
        let newer = try #require(ProjectPackBinding(id: "musicvideo", version: "0.7.10", projectSchema: "musicvideo/4.0.0"))
        #expect(throws: PhaseContractError.registryMismatch("the Music Video project schema is unsupported")) {
            try HostWorkflowKey.resolve(binding: newer, contract: resolved(version: "0.7.10", schema: "musicvideo/4.0.0"))
        }
    }

    /// Versions on the Music Video production contract keep their pin: no upgrade and no update notice in the project.
    @MainActor @Test func versionsOnTheProductionContractKeepTheirPin() throws {
        let pinned = try #require(ProjectPackBinding(id: "musicvideo", version: "0.7.0", projectSchema: "musicvideo/3.0.0"))
        let live = try #require(ProjectPackBinding(id: "musicvideo", version: "0.7.10", projectSchema: "musicvideo/3.0.0"))
        #expect(ProjectPackMigration.usesProductionContract(pinned))
        #expect(ProjectPackMigration.compatibleUpgradeKind(source: pinned, target: live,
            targetMigratesFrom: [], hasRuntimeMigration: false) == nil)
        #expect(PluginUpdateCenter.projectAttention(global: .restartRequired, target: live, current: pinned) == nil)
        #expect(PluginUpdateCenter.projectAttention(global: .updateAvailable, target: live, current: pinned) == nil)
    }

    @Test func mutableCoreDeclarationCannotEnrollAnUnboundSession() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try ProjectScaffold.initProject(home: home, name: "Workflow", mode: .generic)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        #expect(throws: (any Error).self) {
            try PhaseContractRuntime.resolveWorkflow(dataRoot: root, expectedPack: nil, expectedProductionContract: nil)
        }
        let trusted = try #require(try PhaseContractRuntime.resolveWorkflow(dataRoot: root,
            expectedPack: nil, expectedProductionContract: .current))
        #expect(trusted.contractID == "core.production.v2")
        try ProjectPluginSettings.setProductionContract(nil, projectURL: home)
        #expect(throws: (any Error).self) {
            try PhaseContractRuntime.resolveWorkflow(dataRoot: root, expectedPack: nil, expectedProductionContract: .current)
        }
    }

    @Test func unconfirmedStoryFileCannotSatisfyV2Intake() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try ProjectScaffold.initProject(home: home, name: "Workflow", mode: .generic)
        try Data("Unassigned library candidate".utf8).write(to: root.appendingPathComponent("import/script.md"))
        let manifest = try HardStepManifest.decode(Data(#"{"schema":"hardsteps/1.0","phases":[{"phase":"brief","steps":[{"id":"brief.script","attachAs":"script","required":false,"title":"Existing story","symbol":"doc","confirmLabel":"Use story"}]}]}"#.utf8))
        let steps = manifest.steps(for: "brief")
        #expect(steps.count == 1)
        #expect(IntakePlanner.next(steps, dataRoot: root, ledger: .init(), workflowID: "musicvideo.pipeline.v2")?.id == "brief.script")
        #expect(IntakePlanner.next(steps, dataRoot: root, ledger: .init(declined: ["brief.script"]), workflowID: "musicvideo.pipeline.v2")?.id == "brief.script")
    }

    private func resolved(version: String, schema: String, packID: String = "musicvideo") -> ResolvedPhaseContract {
        .init(packID: packID, packVersion: version, engineContract: EngineContract.current, projectSchema: schema,
            manifest: .init(contractID: HostWorkflowKey.musicvideoV2Contract, packID: packID, resourceRoot: "MusicvideoPack",
                hardStepsManifestID: "hardsteps/1.0", display: .init(title: "Music Video"), phases: []),
            hardSteps: .empty, resourceRoot: URL(fileURLWithPath: "/unused"), phases: [])
    }
}
