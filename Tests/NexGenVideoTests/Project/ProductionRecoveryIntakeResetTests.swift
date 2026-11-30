import Foundation
import Testing
import NexGenEngine
@testable import NexGenVideo

@Suite("Production workflow Recovery intake reset")
@MainActor
struct ProductionRecoveryIntakeResetTests {
    @Test func resetPhasesAskForTheirIntakeMaterialAgain() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".ngv")
        defer { try? FileManager.default.removeItem(at: root) }
        let dataRoot = try ProjectScaffold.initProject(home: root, name: "Fixture", mode: .generic)
        try Data("approved brief".utf8).write(to: dataRoot.appendingPathComponent(PipelineLayout.briefFile))
        var gates = Gates(project: "Fixture")
        GatesOperations.approve(&gates, phase: "brief")
        try YAMLArtifactStore(dataRoot: dataRoot).save(gates, to: PipelineLayout.gatesFile)
        _ = try ProjectIdentity.key(for: root)
        try IntakeLedger(declined: ["brief.characters", "brief.locations"]).save(dataRoot: dataRoot)
        let intent = try ProductionWorkflowRecoveryMigration.preview(projectURL: root, source: .core, target: .core)
        try ProductionWorkflowRecoveryMigration.archiveAndReset(intent, staging: root)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: root)
        try ProductionWorkflowRecoveryMigration.finish(intent, staging: root)
        try ProductionWorkflowRecoveryMigration.requireCompleted(intent, staging: root)
        #expect(IntakeLedger.load(dataRoot: dataRoot).declined.isEmpty)
    }
}
