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

    @Test func aShotWithoutASelectedTakeNamesTheNextStepAndOtherFileProblemsKeepTheirReason() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("cut-message-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try CurrentProductionProjectFixture.create(at: home.appendingPathComponent("proj", isDirectory: true), name: "demo")
        let path = PipelineProductionRenderWriter.selectionPath("shot-1")
        let missing = #expect(throws: GateBlocked.self) {
            try PipelineProductionAssemblyController.chosen(at: path) {
                try PipelineProductionRenderWriter.requireSelected(shotID: "shot-1", dataRoot: root)
            }
        }
        #expect(missing?.localizedDescription.contains("select the required takes") == true)
        #expect(throws: ProjectLocalFileError.missingOrNonRegularFile("renders/other.json")) {
            try PipelineProductionAssemblyController.chosen(at: path) { () throws -> Void in
                throw ProjectLocalFileError.missingOrNonRegularFile("renders/other.json")
            }
        }
        #expect(throws: ProjectLocalFileError.escapedProject(path)) {
            try PipelineProductionAssemblyController.chosen(at: path) { () throws -> Void in throw ProjectLocalFileError.escapedProject(path) }
        }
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

    @Test func oneRenderReadinessCheckVerifiesTheReviewAndTheCutOnce() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession)
        defer { fixture.document.close() }
        let editor = fixture.editor
        let home = try #require(editor.workingRoot)
        try NativeGateWriter.rewind(projectDir: home, targetPhase: "render", declaredPack: nil,
            declaredProductionContract: .current, executionCoordinator: editor.pipelinePhaseRunCoordinator)
        func readiness(_ pass: PipelineEvidenceReadPass) async -> NativeGateControlReadiness {
            await NativeGateWriter.controlReadiness(projectDir: home, phase: "render", declaredPack: nil,
                declaredProductionContract: .current, editor: editor,
                executionCoordinator: editor.pipelinePhaseRunCoordinator, pass: pass)
        }
        // The phase requirement, its lineage and the live cut each ask for the whole evidence.
        let expected: [PipelineEvidenceReadPass.Check: Int] = [.assembly: 1, .renderReview(approval: true): 1]
        let assembled = PipelineEvidenceReadPass()
        let ready = await readiness(assembled)
        #expect(ready.approval.isReady, "\(ready.approval.blocker ?? "")")
        #expect(assembled.verifications == expected)

        let trackIndex = try #require(editor.timeline.tracks.firstIndex { $0.type == .video && !$0.clips.isEmpty })
        editor.timeline.tracks[trackIndex].clips[0].opacity = 0.5
        let edited = PipelineEvidenceReadPass()
        let drifted = await readiness(edited)
        #expect(!drifted.approval.isReady)
        #expect(edited.verifications == expected)
    }

    @Test func aReadPassStillSeesASourceChangedAfterItsVerification() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession)
        defer { fixture.document.close() }
        let root = fixture.dataRoot
        let pass = PipelineEvidenceReadPass()
        let digests = FileDigestReadinessCache()
        let verified = try pass.reading(digests: digests) { try PipelineProductionAssemblyWriter.verifyCurrent(dataRoot: root) }
        #expect(PipelineEvidenceReadPass.current == nil)
        let media = try #require(verified.receipt.media.first)
        let url = try ProjectLocalFile.resolve(media.source.path, dataRoot: root)
        let original = try Data(contentsOf: url)
        defer { try? original.write(to: url) }
        try (original + Data("changed source".utf8)).write(to: url)
        #expect(throws: (any Error).self) {
            try pass.reading(digests: digests) { _ = try PipelineProductionAssemblyWriter.verifyCurrent(dataRoot: root) }
        }
        #expect(pass.verifications[.assembly] == 1)
    }

    @Test func aSavedCopyOfAFinishedProductionStaysAssembledAndExportable() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession)
        defer { fixture.document.close() }
        let copy = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Assembled copy \(UUID().uuidString).ngv")
        defer { try? FileManager.default.removeItem(at: copy) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            fixture.document.save(to: copy, ofType: VideoProject.typeIdentifier, for: .saveToOperation) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        #expect(ProjectIdentity.existingUUID(for: copy) != fixture.editor.projectId)

        let reopened = try await VideoProject.load(from: copy)
        defer { reopened.close() }
        reopened.prepareEditorSession(presentation: .editorSession)
        await reopened.generationRestorationTask?.value
        let editor = reopened.editorViewModel
        let working = try #require(editor.workingRoot)
        let root = try #require(DataRootResolver.dataRoot(of: working))
        let assembly = try await PipelineProductionAssemblyController.capture(editor: editor)
        #expect(assembly.state == .assembled)
        let export = try await ProductionExportBinding.capture(timeline: editor.timeline, resolver: editor.mediaResolver.snapshot())
        #expect(export != nil)

        // Without the recorded origin the same evidence belongs to another project.
        let settings = working.appendingPathComponent(ProjectPluginSettings.filename)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])
        json["copiedFrom"] = [UUID().uuidString]
        try JSONSerialization.data(withJSONObject: json).write(to: settings, options: .atomic)
        #expect(throws: (any Error).self) { _ = try PipelineProductionAssemblyWriter.verifyCurrent(dataRoot: root) }
    }
}
