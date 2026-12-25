import Foundation
import Testing
@testable import NexGenEngine
@testable import MusicvideoPlugin

@Suite("Production style lineage")
struct ProductionStyleLineageTests {
    @Test("a resolved style belongs to the approved Production Design artifacts")
    func styleIsAnArtifact() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = try ProjectScaffold.initProject(home: home, name: "lineage")
        defer { try? FileManager.default.removeItem(at: home) }
        try YAMLArtifactStore(dataRoot: root).save(
            try ProductionDesign(project: "lineage", generated: "2026-09-08", generator: "test",
                                 visualMedium: .liveActionRealistic, colorScript: ["opening": "warm amber"]),
            to: PipelineLayout.productionDesignFile
        )
        func paths() throws -> [String] {
            try MusicvideoProductionLineageV2.artifactPaths(phase: "production_design", dataRoot: root)
        }
        #expect(try paths() == [PipelineLayout.productionDesignFile])
        let style = root.appendingPathComponent(ResolvedProductionStyleV1.relativePath)
        try FileManager.default.createDirectory(at: style.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("style".utf8).write(to: style)
        #expect(try paths().contains(ResolvedProductionStyleV1.relativePath))
    }
}
