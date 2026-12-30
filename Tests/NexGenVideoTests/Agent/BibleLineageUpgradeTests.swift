import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Bible reference lineage upgrade")
struct BibleLineageUpgradeTests {
    private func project() throws -> (home: URL, root: URL) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("bible-lineage-\(UUID().uuidString)")
        let root = try ProjectScaffold.initProject(home: home, name: "lineage")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bible"), withIntermediateDirectories: true)
        return (home, root)
    }

    /// Stands in for the phase providers: every phase from the Bible on sees the marker.
    private func snapshot(_ phase: String, root: URL) -> PhaseLineageSnapshot {
        let marker = BibleReferenceLineageV1.isEnabled(dataRoot: root) ? "marked" : "plain"
        return .init(inputFingerprint: phase == "bible" ? "inputs" : marker, artifactFingerprint: phase == "bible" ? marker : phase)
    }

    @Test func approvalAddsTheLineageAndKeepsCurrentPhasesCurrent() throws {
        let (home, root) = try project()
        defer { try? FileManager.default.removeItem(at: home) }
        try PipelineLineageStore.record(phase: "bible", snapshot: snapshot("bible", root: root), dataRoot: root)
        try PipelineLineageStore.record(phase: "shotlist", snapshot: snapshot("shotlist", root: root), dataRoot: root)
        let outdated = PhaseLineageSnapshot(inputFingerprint: "older", artifactFingerprint: "sanity")
        try PipelineLineageStore.record(phase: "sanity", snapshot: outdated, dataRoot: root)
        var written = false
        try PipelineBibleLineageUpgrade.add(phases: ["bible", "shotlist", "sanity", "frames"], dataRoot: root,
                                            snapshot: { snapshot($0, root: root) }, write: { written = true })
        #expect(written && BibleReferenceLineageV1.isEnabled(dataRoot: root))
        for phase in ["bible", "shotlist"] {
            try PipelineLineageStore.requireCurrent(phase: phase, snapshot: snapshot(phase, root: root), dataRoot: root)
        }
        let stored = try #require(try PipelineLineageStore.loadIfPresent(dataRoot: root))
        #expect(stored.phases["sanity"]?.snapshot == outdated && stored.phases["frames"] == nil)
    }

    @Test func aFailedApprovalLeavesTheOldLineage() throws {
        let (home, root) = try project()
        defer { try? FileManager.default.removeItem(at: home) }
        try PipelineLineageStore.record(phase: "bible", snapshot: snapshot("bible", root: root), dataRoot: root)
        #expect(throws: GateBlocked.self) {
            try PipelineBibleLineageUpgrade.add(phases: ["bible"], dataRoot: root, snapshot: { snapshot($0, root: root) },
                                                write: { throw GateBlocked("disk full") })
        }
        #expect(!BibleReferenceLineageV1.isEnabled(dataRoot: root))
        try PipelineLineageStore.requireCurrent(phase: "bible", snapshot: snapshot("bible", root: root), dataRoot: root)
    }
}
