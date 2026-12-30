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
}
