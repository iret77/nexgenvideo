import Foundation
import Testing
@testable import NexGenVideo
import NexGenEngine

@MainActor
@Suite("Production render record authority")
struct ProductionRenderRecordAuthorityTests {
    @Test("Core render-record preparation requires the independently trusted production contract")
    func coreBindingCannotBeInferred() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try ProjectScaffold.initProject(home: home, name: "Authority", mode: .generic)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        let manifest = RenderManifest(project: "Authority", phase: "frames")
        let frames = FramesManifest(project: "Authority", generated: "2026-10-18T00:00:00Z")
        #expect(throws: (any Error).self) {
            try PipelineRenderRecordWriter.publish(manifest: manifest, proof: nil, routingProof: nil,
                framesManifest: frames, replacingShotID: nil, preparedLastFrame: nil, reconciledLastFrames: [:],
                expectedPublicationTransactionID: nil, dataRoot: root, declaredProductionContract: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(PipelineLayout.renderManifestFile(phase: "frames")).path))
        let publication = try PipelineRenderRecordWriter.publish(manifest: manifest, proof: nil, routingProof: nil,
            framesManifest: frames, replacingShotID: nil, preparedLastFrame: nil, reconciledLastFrames: [:],
            expectedPublicationTransactionID: nil, dataRoot: root, declaredProductionContract: .current)
        let snapshot = try PipelineRenderRecordWriter.loadMutationSnapshot(dataRoot: root, phase: "frames",
            declaredProductionContract: .current)
        #expect(snapshot.publication == publication)
        #expect(snapshot.framesManifest == frames)
    }

    @Test("A take accepted before keeps its last frame when it is selected again")
    func lastFrameIsReusedOnReselection() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try ProjectScaffold.initProject(home: home, name: "Reselection", mode: .generic)
        let namespace = ProductionOutputNamespace.Record(schema: "production-output-namespace/v1",
            id: UUID().uuidString.lowercased(), protectedPaths: [])
        try PlanningWriterIO.json(namespace).write(to: root.appendingPathComponent(ProductionOutputNamespace.relativePath))
        let video = try await FixtureVideo.write(scenes: [.init(rgb: (200, 40, 40), seconds: 1)])
        defer { try? FileManager.default.removeItem(at: video) }
        try FileManager.default.copyItem(at: video, to: home.appendingPathComponent("take.mp4"))
        let output = CanonicalArtifactReferenceV1(id: "take", role: "output", path: "take.mp4", sha256: try FileDigest.sha256(of: video))
        let record = PipelineProductionRenderWriter.Record(schema: "production-render-record/v1", projectKey: "fixture",
            shotID: UUID().uuidString, takeID: String(repeating: "a", count: 64), projection: output, generation: output,
            submission: output, output: output, durationValue: 1, durationTimescale: 1)

        let accepted = try await PipelineProductionRenderWriter.prepareLastFrame(record: record, dataRoot: root)
        let frame = home.appendingPathComponent(accepted.proof.path)
        let proof = root.appendingPathComponent(PipelineRenderTakeStore.lastFrameProofPath(id: record.takeID))
        for folder in [frame, proof] {
            try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try accepted.data.write(to: frame)
        try PlanningWriterIO.json(accepted.proof).write(to: proof)

        // No publication names this take any more, as after selecting another take.
        let again = try await PipelineProductionRenderWriter.prepareLastFrame(record: record, dataRoot: root)
        #expect(again.proof == accepted.proof)
        #expect(again.data == accepted.data)

        try Data("replaced".utf8).write(to: frame)
        await #expect(throws: (any Error).self) {
            _ = try await PipelineProductionRenderWriter.prepareLastFrame(record: record, dataRoot: root)
        }
    }
}
