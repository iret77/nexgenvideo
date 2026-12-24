import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Music Video 0.6.0 projects upgrade to the Bible-first workflow")
struct SupersededMusicvideoUpgradeTests {
    @Test func upgradeKeepsPlanningThroughScriptAndCountsNoEarlierSketch() async throws {
        let context = try await CurrentMusicvideoFixture.makeStoryboard()
        let working = try #require(context.editor.workingRoot)
        let package = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".ngv")
        defer {
            context.document.close()
            context.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: context.packageURL)
            try? FileManager.default.removeItem(at: package)
        }
        #expect(context.editor.projectState?.nextPhaseName == "storyboard")
        try FileManager.default.copyItem(at: working, to: package)
        let old = try #require(ProjectPackBinding(id: "musicvideo", version: "0.6.0", projectSchema: "musicvideo/3.0.0"))
        let target = try CurrentMusicvideoFixture.binding
        try ProjectPluginSettings.setActivePlugin(old, projectURL: package)
        let root = try #require(DataRootResolver.dataRoot(of: package))
        let script = try Data(contentsOf: root.appendingPathComponent(ScriptV1.currentPath))

        let intent = try ProductionWorkflowRecoveryMigration.preview(projectURL: package, source: .pack(old), target: .pack(target))
        #expect(intent.archivePaths.contains("pipeline/" + StoryboardV2.currentPath))
        try ProductionWorkflowRecoveryMigration.archiveAndReset(intent, staging: package)
        try ProjectPluginSettings.setActivePlugin(target, projectURL: package)
        try ProductionWorkflowRecoveryMigration.finish(intent, staging: package)

        let state = try ProjectStateBuilder.buildSnapshot(dataRoot: root, order: CurrentMusicvideoFixture.phases)
        #expect(state.nextPhase == "storyboard")
        let gates = try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile)
        #expect(Set(gates.gates.filter { $0.value.approved }.keys)
            == ["project_init", "analysis", "brief", "production_design", "treatment", "script"])
        #expect(try Data(contentsOf: root.appendingPathComponent(ScriptV1.currentPath)) == script)
        for path in [StoryboardV2.currentPath, StoryboardTimingV1.currentPath, PipelineStoryboardSketchAssignments.path] {
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path))
        }
        let proofs = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(StoryboardSketchProofV1.directory).path)) ?? []
        #expect(proofs.isEmpty)
        let harness = PipelineAgentHarness()
        #expect(throws: ToolError.self) {
            try harness.guardCurrentPhaseWork(tool: .compileStoryboardSketch, dataRoot: root,
                declaredPack: "musicvideo", declaredBinding: target, declaredProductionContract: nil)
        }
        try harness.guardPhaseWork(tool: .writeStoryboardBundle, phase: "storyboard", dataRoot: root,
            declaredPack: "musicvideo", declaredBinding: target, declaredProductionContract: nil)
    }

    @Test func approvalsThroughScriptAreKeptWhenNeitherPackIsLoadedForTheReview() async throws {
        let context = try await CurrentMusicvideoFixture.makeStoryboard()
        let working = try #require(context.editor.workingRoot)
        let package = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".ngv")
        defer {
            context.document.close()
            context.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: context.packageURL)
            try? FileManager.default.removeItem(at: package)
        }
        try FileManager.default.copyItem(at: working, to: package)
        let old = try #require(ProjectPackBinding(id: "musicvideo", version: "0.6.0", projectSchema: "musicvideo/3.0.0"))
        let target = try CurrentMusicvideoFixture.binding
        try ProjectPluginSettings.setActivePlugin(old, projectURL: package)
        let root = try #require(DataRootResolver.dataRoot(of: package))

        let intent = try ProductionWorkflowRecoveryMigration.preview(projectURL: package, source: .pack(old), target: .pack(target),
            residentContract: { _ in nil })
        #expect(intent.startupProofs.map(\.phase) == ["project_init", "analysis", "brief", "production_design", "treatment", "script"])
        try ProductionWorkflowRecoveryMigration.archiveAndReset(intent, staging: package)
        try ProjectPluginSettings.setActivePlugin(target, projectURL: package)
        try ProductionWorkflowRecoveryMigration.finish(intent, staging: package)

        let gates = try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile)
        #expect(Set(gates.gates.filter { $0.value.approved }.keys)
            == ["project_init", "analysis", "brief", "production_design", "treatment", "script"])
    }
}
