import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Native review decisions survive unchanged inputs")
struct PipelineRenderReviewRetentionTests {
    @Test func repeatedCaptureAndReviewPreserveAnAcceptedConcern() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession) { context in
            let board = try PlanningWriterIO.storyboard(dataRoot: context.dataRoot)
            let snapshot = try await PipelineRenderReviewWriter.capture(editor: context.editor)
            #expect(Set(snapshot.references.map(\.id)).count == snapshot.references.count)
            for reference in board.references {
                #expect(snapshot.references.contains(reference))
            }
            let shot = try #require(snapshot.shots.first)
            let finding = RenderReviewV1.Finding(id: "camera-choice", kind: .semanticConcern, category: .camera,
                shotIDs: [shot.shotID], message: "The deliberately static camera needs an editorial decision.",
                evidence: [try #require(shot.review.evidence.first)])
            let first = try await PipelineRenderReviewWriter.recordNativeReview(snapshot: snapshot, findings: [finding], editor: context.editor)
            let accepted = try await PipelineRenderReviewWriter.acceptFinding(id: finding.id,
                reason: "Keep the fixed camera to preserve the abstract composition.",
                expectedFingerprint: PipelineRenderReviewWriter.fingerprint(first), editor: context.editor)
            let receipt = try #require(accepted.findings.first?.acceptance)
            let bytes = try Data(contentsOf: ProjectLocalFile.resolve(receipt.path, dataRoot: context.dataRoot))
            let repeated = try await PipelineRenderReviewWriter.capture(editor: context.editor)
            #expect(repeated.fingerprint == snapshot.fingerprint)
            let rereview = try await PipelineRenderReviewWriter.recordNativeReview(snapshot: repeated, findings: [], editor: context.editor)
            #expect(rereview.findings == accepted.findings)
            #expect(rereview.header.revision > accepted.header.revision)
            #expect(try Data(contentsOf: ProjectLocalFile.resolve(receipt.path, dataRoot: context.dataRoot)) == bytes)
            try PipelineRenderReviewWriter.requireCurrent(rereview, context.dataRoot)

            // Reviewing unchanged inputs again and again makes the history longer, not the check deeper.
            var newest = rereview
            for _ in 0..<8 {
                newest = try await PipelineRenderReviewWriter.recordNativeReview(snapshot: repeated, findings: [], editor: context.editor)
            }
            var checked: [Int] = [], depths = Set<Int>()
            try PipelineRenderReviewWriter.verifyEvidence(newest, context.dataRoot) { review in
                checked.append(review.header.revision)
                depths.insert(Thread.callStackReturnAddresses.count)
            }
            #expect(checked == Array((accepted.header.revision...newest.header.revision).reversed()))
            #expect(checked.count == 10)
            #expect(depths.count == 1)
            // The oldest review of these inputs is still part of the check.
            let evidence = try ProjectLocalFile.resolve(accepted.reviewEvidence.path, dataRoot: context.dataRoot)
            let recorded = try Data(contentsOf: evidence)
            try (recorded + Data("\n".utf8)).write(to: evidence)
            #expect(throws: (any Error).self) { try PipelineRenderReviewWriter.verifyEvidence(newest, context.dataRoot) }
            try recorded.write(to: evidence)
            try PipelineRenderReviewWriter.requireCurrent(newest, context.dataRoot)
        }
        defer { context.document.close() }
        let final = try #require(try PipelineRenderReviewWriter.loadIfPresent(dataRoot: context.dataRoot))
        #expect(final.findings.count == 1)
        #expect(final.findings.first?.acceptance != nil)
        try PipelineRenderReviewWriter.requireCurrent(final, context.dataRoot)
    }

    @Test func agentCopyCannotAliasNativeBibleAssetsByChangingCase() throws {
        for path in ["bible/location/Native-Panorama-view.png", "bible/location/SPATIAL-view.png",
                     "bible/Native-Panorama-Selections/receipt.png", "Render-Review/current.v1.json"] {
            #expect(throws: ToolError.self) { try ToolExecutor.requirePipelineAssetCopyPath(path, source: false) }
        }
        try ToolExecutor.requirePipelineAssetCopyPath("bible/location/model-sheet.png", source: false)
        try ToolExecutor.requirePipelineAssetCopyPath("production_design/refs/Style.png", source: false)
    }
}
