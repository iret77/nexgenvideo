import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Lineage path memo of one cockpit read pass")
struct ProductionLineagePathMemoTests {
    @Test func lineagePathMemoStillHashesEveryFileInsideOnePass() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeScript(presentation: .editorSession)
        defer { context.document.close() }
        let root = context.dataRoot
        let plain = try ProductionPlanningLineageV2.snapshot(phase: "script", dataRoot: root)
        let url = root.appendingPathComponent(PipelineLayout.projectFile)
        let original = try Data(contentsOf: url)
        defer { try? original.write(to: url) }
        try ProductionPlanningLineageV2.$pathMemo.withValue(ProductionPlanningLineagePathMemo()) {
            let first = try ProductionPlanningLineageV2.snapshot(phase: "script", dataRoot: root)
            #expect(first == plain)
            try (original + Data("\n".utf8)).write(to: url)
            let changed = try ProductionPlanningLineageV2.snapshot(phase: "script", dataRoot: root)
            #expect(changed.inputFingerprint != first.inputFingerprint)
        }
        try original.write(to: url)
        let added = root.appendingPathComponent("analysis/affect.json")
        #expect(!FileManager.default.fileExists(atPath: added.path))
        try ProductionPlanningLineageV2.$pathMemo.withValue(ProductionPlanningLineagePathMemo()) {
            #expect(try ProductionPlanningLineageV2.snapshot(phase: "script", dataRoot: root) == plain)
            try FileManager.default.createDirectory(at: added.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: added)
            let grown = try ProductionPlanningLineageV2.snapshot(phase: "script", dataRoot: root)
            #expect(grown.inputFingerprint != plain.inputFingerprint)
        }
        try FileManager.default.removeItem(at: added)
        #expect(try ProductionPlanningLineageV2.snapshot(phase: "script", dataRoot: root) == plain)
    }

    @Test func aSpatialInventoryWrittenInsideOnePassCounts() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeScript(presentation: .editorSession)
        defer { context.document.close() }
        let root = context.dataRoot
        let project = try YAMLArtifactStore(dataRoot: root).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
        try ProductionPlanningLineageV2.$pathMemo.withValue(ProductionPlanningLineagePathMemo()) {
            let before = try ProductionPlanningLineageV2.snapshot(phase: "production_design", dataRoot: root)
            let index = "production_design/spatial/index.v1.json"
            let inventory = root.appendingPathComponent(ProductionSpatialInventoryV1.currentPath)
            try FileManager.default.createDirectory(at: inventory.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: root.appendingPathComponent(index))
            try JSONEncoder().encode(ProductionSpatialInventoryV1(projectID: project, references: [
                .init(id: "spatial-index", role: "core.spatial-index", path: index, sha256: FileDigest.sha256(of: Data("{}".utf8))),
            ])).write(to: inventory)
            let after = try ProductionPlanningLineageV2.snapshot(phase: "production_design", dataRoot: root)
            #expect(after.artifactFingerprint != before.artifactFingerprint)
        }
    }

    @Test func aScenePlanWaiverWrittenInsideOnePassCounts() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makePromotion(knowledge: .v3_8_2)
        defer { context.document.close() }
        let root = context.dataRoot
        let waivers = root.appendingPathComponent(ScenePlanWaiverLogV1.relativePath)
        #expect(!FileManager.default.fileExists(atPath: waivers.path))
        try ProductionPlanningLineageV2.$pathMemo.withValue(ProductionPlanningLineagePathMemo()) {
            let before = try HostProductionPhaseLineage.snapshot(phase: "shotlist", dataRoot: root)
            try Data("{}".utf8).write(to: waivers)
            let after = try HostProductionPhaseLineage.snapshot(phase: "shotlist", dataRoot: root)
            #expect(after.artifactFingerprint != before.artifactFingerprint)
        }
    }
}
