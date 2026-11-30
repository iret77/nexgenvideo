import Foundation
import Testing
import NexGenEngine
@testable import NexGenVideo

@Suite("Production workflow Recovery intake reset")
@MainActor
struct ProductionRecoveryIntakeResetTests {
    @Test func packResetOffersPreparedIdentitiesAgainFromHistory() throws {
        _ = try CurrentMusicvideoFixture.load()
        let package = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".ngv")
        defer { try? FileManager.default.removeItem(at: package) }
        let dataRoot = try ProjectScaffold.initProject(home: package, name: "Identity reset", mode: .beat)
        let stage = dataRoot.appendingPathComponent("import/locations/stage/Stage.png")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let image = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl6ITsAAAAASUVORK5CYII="))
        try image.write(to: stage)
        let notes = dataRoot.appendingPathComponent("import/characters/ghost/notes.txt")
        try FileManager.default.createDirectory(at: notes.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: notes)
        try IntakeLedger(declined: ["brief.characters", "brief.locations"]).save(dataRoot: dataRoot)
        let source = try #require(ProjectPackBinding(id: "musicvideo", version: "0.5.0", projectSchema: "musicvideo/2.0.0"))
        let target = try CurrentMusicvideoFixture.binding
        try ProjectPluginSettings.setActivePlugin(source, projectURL: package)
        _ = try ProjectIdentity.key(for: package)
        let intent = try ProductionWorkflowRecoveryMigration.preview(projectURL: package, source: .pack(source), target: .pack(target))
        #expect(intent.archivePaths.contains("pipeline/import/locations/stage/Stage.png"))
        #expect(!intent.archivePaths.contains { $0.hasSuffix(".gitkeep") })
        try ProductionWorkflowRecoveryMigration.archiveAndReset(intent, staging: package)
        try ProjectPluginSettings.setActivePlugin(target, projectURL: package)
        try ProductionWorkflowRecoveryMigration.finish(intent, staging: package)
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(!IntakeSatisfaction.isSatisfied(.location, dataRoot: dataRoot))
        #expect(IntakeLedger.load(dataRoot: dataRoot).declined.isEmpty)
        func scope(_ role: PreviousWorkflowMaterialRole) -> PreviousWorkflowMaterialScope {
            .init(projectID: ProjectIdentity.existingUUID(for: package) ?? "missing", workingRoot: package, workingCopyKey: "reset-key",
                workingCopyGeneration: UUID(), dialogID: "intake-\(role.rawValue)", role: role)
        }
        let locations = try PipelinePreviousWorkflowMaterial.load(scope: scope(.location))
        #expect(locations.items.map(\.displayName) == ["Stage"])
        #expect(locations.items.first?.selection.expectedFiles.map(\.relativePath)
            == ["pipeline/migration-history/" + intent.fingerprint + "/pipeline/import/locations/stage/Stage.png"])
        let characters = try PipelinePreviousWorkflowMaterial.load(scope: scope(.character))
        #expect(characters.items.isEmpty && characters.unavailableCount == 1)
    }
}
