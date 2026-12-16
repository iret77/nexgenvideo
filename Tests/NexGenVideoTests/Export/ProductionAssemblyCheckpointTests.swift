import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Production assembly verification once per checkpoint")
struct ProductionAssemblyCheckpointTests {
    @Test func oneAssemblyVerificationCarriesWhatTheStandaloneChecksReturn() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession)
        defer { fixture.document.close() }
        let root = fixture.dataRoot
        let verified = try await Task.detached { try PipelineProductionAssemblyWriter.verifyCurrent(dataRoot: root) }.value
        #expect(verified.proof == (try PipelineProductionAssemblyWriter.requireCurrent(dataRoot: root)))
        #expect(verified.references == (try PipelineProductionAssemblyWriter.artifactReferences(dataRoot: root)))
        let receipt = try PlanningWriterIO.reference(PipelineProductionAssemblyWriter.receiptPath, id: "host-assembly",
            role: "host.production-assembly", dataRoot: root)
        #expect(verified.references.contains { $0.path == receipt.path && $0.sha256 == receipt.sha256 })
        #expect(verified.receipt == (try PlanningWriterIO.read(PipelineProductionAssemblyWriter.Receipt.self,
            at: PipelineProductionAssemblyWriter.receiptPath, dataRoot: root)))
    }

    @Test func receiptBytesChangedAfterAnExportCheckpointFailTheNextOne() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession)
        defer { fixture.document.close() }
        let root = fixture.dataRoot
        let timeline = fixture.editor.timeline
        let resolver = fixture.editor.mediaResolver.snapshot()
        let captured = try await ProductionExportBinding.capture(timeline: timeline, resolver: resolver)
        let snapshot = try #require(captured)
        try await ProductionExportBinding.revalidate(snapshot, timeline: timeline, resolver: resolver)
        let url = root.appendingPathComponent(PipelineProductionAssemblyWriter.receiptPath)
        let original = try Data(contentsOf: url)
        defer { try? original.write(to: url) }
        // Same decoded receipt, different bytes: only a fresh check of the file at this checkpoint sees it.
        try (original + Data("\n".utf8)).write(to: url)
        await #expect(throws: (any Error).self) {
            try await ProductionExportBinding.revalidate(snapshot, timeline: timeline, resolver: resolver)
        }
        try original.write(to: url)
        try await ProductionExportBinding.revalidate(snapshot, timeline: timeline, resolver: resolver)
    }

    @Test func sourceMediaChangedAfterAVerificationFailsEveryLaterCheckpoint() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession)
        defer { fixture.document.close() }
        let root = fixture.dataRoot
        let timeline = fixture.editor.timeline
        let resolver = fixture.editor.mediaResolver.snapshot()
        let verified = try await Task.detached { try PipelineProductionAssemblyWriter.verifyCurrent(dataRoot: root) }.value
        let media = try #require(verified.receipt.media.first)
        let url = try ProjectLocalFile.resolve(media.source.path, dataRoot: root)
        let original = try Data(contentsOf: url)
        defer { try? original.write(to: url) }
        try (original + Data("changed source".utf8)).write(to: url)
        #expect(throws: (any Error).self) { _ = try PipelineProductionAssemblyWriter.verifyCurrent(dataRoot: root) }
        #expect(throws: (any Error).self) { _ = try PipelineProductionAssemblyWriter.artifactReferences(dataRoot: root) }
        await #expect(throws: (any Error).self) {
            _ = try await ProductionExportBinding.capture(timeline: timeline, resolver: resolver)
        }
    }
}
