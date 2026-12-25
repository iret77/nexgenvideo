import AppKit
import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Production planning through real writers and approval gates")
struct ProductionPlanningWorkflowTests {
    /// A Core production project passes every mutation gate its own session declares (#1539).
    @Test func aCoreProjectPassesTheGatesWithItsTrustedProductionContract() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeScript(presentation: .editorSession, pinsCurrentKnowledge: true)
        defer { fixture.document.close() }
        let editor = fixture.editor, home = try #require(editor.workingRoot)
        #expect(editor.declaredProductionContract == .current)
        _ = try ProjectPackGate.requireLiveMutation(projectURL: home, declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        // Leaving the contract out is a different session's trust and is refused.
        #expect(throws: ProjectFormatSettingsUnavailableError.self) {
            _ = try ProjectPackGate.requireLiveMutation(projectURL: home, declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding, declaredProductionContract: nil)
        }
        let recovery = await fixture.executor.execute(name: "recover_confirmed_identity_provenance", args: [:])
        let recoveryText = recovery.content.compactMap { if case .text(let value) = $0 { value } else { nil } }.joined(separator: "\n")
        #expect(!recoveryText.contains("do not match the production workflow trusted by this session"), "\(recoveryText)")
        // init_project is for format-pack projects, and a production records renders only for frames and final.
        // Both are refused before the working copy is touched: a saved production stays byte for byte as it is
        // and does not turn unsaved.
        func files() throws -> [String: String] {
            let paths = FileManager.default.enumerator(at: home, includingPropertiesForKeys: [.isRegularFileKey])?
                .compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true } ?? []
            return try Dictionary(uniqueKeysWithValues: paths.map { ($0.path, try FileDigest.sha256(of: $0)) })
        }
        let key = try #require(editor.openWorkingCopyKey)
        ProjectWorkingCopy.markSaved(key: key)
        let unsaved = home.appendingPathComponent(".ngv-dirty")
        let before = try files()
        #expect(!FileManager.default.fileExists(atPath: unsaved.path))
        let refusals: [(name: String, args: [String: Any], reason: String)] = [
            ("init_project", ["name": ProductionPlanningAcceptanceFixture.projectName],
             "Production is started in the app with Start Production"),
            ("record_render", ["phase": "preview", "shot_id": "shot-1", "output": "render/shot-1.mp4"],
             "Production V2 records renders only for phase frames or final"),
        ]
        for refusal in refusals {
            let result = await fixture.executor.execute(name: refusal.name, args: refusal.args)
            let text = result.content.compactMap { if case .text(let value) = $0 { value } else { nil } }.joined(separator: "\n")
            #expect(result.isError && text.contains(refusal.reason), "\(refusal.name): \(text)")
            #expect(try files() == before, "\(refusal.name) changed the working copy")
            #expect(!FileManager.default.fileExists(atPath: unsaved.path), "\(refusal.name) marked the saved production unsaved")
        }
    }

    @Test func changedSketchBlocksStoryboardApprovalButRemainsRepairable() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeScript()
        defer { fixture.document.close() }
        try await ProductionPlanningAcceptanceFixture.approve("script", in: fixture)
        let missing = try await ProductionPlanningAcceptanceFixture.writeStoryboard(in: fixture)
        #expect(missing.timing.shots.count == 2)
        let assigned = try await ProductionPlanningAcceptanceFixture.attachSketches(in: fixture)
        #expect(assigned.timing.shots.map(\.id) == missing.timing.shots.map(\.id))
        let image = try #require(assigned.timing.shots.first?.moments.first?.asset?.image)
        let imageURL = fixture.dataRoot.appendingPathComponent(image.path)
        try Data("changed image bytes".utf8).write(to: imageURL)
        await #expect(throws: (any Error).self) {
            try await ProductionPlanningAcceptanceFixture.approve("storyboard", in: fixture)
        }
        let repairable = try PlanningWriterIO.storyboard(dataRoot: fixture.dataRoot, requireVisuals: false)
        #expect(repairable.timing.shots.map(\.id) == assigned.timing.shots.map(\.id))
        let repaired = try await ProductionPlanningAcceptanceFixture.attachSketches(in: fixture)
        #expect(repaired.fingerprint != assigned.fingerprint)
        let firstImage = try #require(repaired.timing.shots.first?.moments.first?.asset?.image)
        let target = try #require(repaired.timing.shots.last)
        let targetMoment = try #require(target.moments.first)
        let duplicated = try await PipelineStoryboardEditor.attachImage(
            from: fixture.dataRoot.appendingPathComponent(firstImage.path), shotID: target.id, momentID: targetMoment.id,
            expectedFingerprint: repaired.fingerprint, editor: fixture.editor)
        let secondImage = try #require(duplicated.timing.shots.last?.moments.first?.asset?.image)
        #expect(firstImage.id == secondImage.id)
        #expect(firstImage.sha256 == secondImage.sha256)
        #expect(firstImage.path != secondImage.path)
        try await ProductionPlanningAcceptanceFixture.approve("storyboard", in: fixture)
        #expect(fixture.editor.projectState?.nextPhaseName == "shot_planning")
        let draft = try await ProductionPlanningAcceptanceFixture.writeShotPlanning(in: fixture)
        #expect(draft.shots.map(\.shotID) == assigned.timing.shots.map(\.id))
        #expect(Set(draft.header.inputs.map(\.id)).count == draft.header.inputs.count)
        let ledgerPath = ContinuityLedgerV1.versionPath(.shotPlanning, revision: draft.header.revision)
        #expect(Set(draft.header.inputs.map(\.path)) == Set(duplicated.references.map(\.path)).union([ledgerPath]))
        for reference in duplicated.references {
            #expect(draft.header.inputs.contains { $0.path == reference.path && $0.sha256 == reference.sha256 && $0.role == reference.role })
        }
        var imported = draft
        let video = try await ProductionPlanningAcceptanceFixture.makeSourceVideo()
        defer { try? FileManager.default.removeItem(at: video) }
        for (index, original) in draft.shots.enumerated() {
            let candidate = ShotPlanningDraftV1.ShotIntent(shotID: original.shotID, sourceMode: .imported,
                camera: original.camera, obligations: [])
            imported = try await PipelineShotPlanningEditor.attachSource(from: video, to: candidate, in: imported, editor: fixture.editor)
            let selected = try #require(imported.shots.first { $0.shotID == original.shotID })
            let source = try #require(selected.source)
            imported = try await PipelineShotPlanningEditor.replace(.init(shotID: original.shotID, sourceMode: .imported,
                source: source, camera: selected.camera, obligations: [], sourceInputRange: .init(source: source,
                    timebase: ProductionPlanningAcceptanceFixture.timebase, startTicks: Int64(index) * 2_400, durationTicks: 2_400)),
                in: imported, editor: fixture.editor)
        }
        try await ProductionPlanningAcceptanceFixture.approve("shot_planning", in: fixture)
        try await ProductionPlanningAcceptanceFixture.writeBible(in: fixture)
        _ = try await ProductionPlanningAcceptanceFixture.prepareImportedAssets(in: fixture)
        try await ProductionPlanningAcceptanceFixture.approve("bible", in: fixture)
        let projection = try await ProductionPlanningAcceptanceFixture.promoteImported(in: fixture)
        #expect(projection.shots.map(\.id) == draft.shots.map(\.shotID))
        for reference in duplicated.references {
            #expect(projection.header.inputs.contains { $0.path == reference.path && $0.sha256 == reference.sha256 })
        }
    }

    @Test func staleNativeStoryboardEditCannotOverwriteANewerRevision() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeScript()
        defer { fixture.document.close() }
        try await ProductionPlanningAcceptanceFixture.approve("script", in: fixture)
        _ = try await ProductionPlanningAcceptanceFixture.writeStoryboard(in: fixture)
        let original = try await ProductionPlanningAcceptanceFixture.attachSketches(in: fixture)
        let reordered = try await PipelineStoryboardEditor.apply(.reorder(shotIDs: Array(original.timing.shots.map(\.id).reversed())),
            expectedFingerprint: original.fingerprint, editor: fixture.editor)
        #expect(reordered.fingerprint != original.fingerprint)
        let before = try Data(contentsOf: fixture.dataRoot.appendingPathComponent(StoryboardTimingV1.currentPath))
        await #expect(throws: (any Error).self) {
            try await PipelineStoryboardEditor.apply(.reorder(shotIDs: original.timing.shots.map(\.id)),
                expectedFingerprint: original.fingerprint, editor: fixture.editor)
        }
        #expect(try Data(contentsOf: fixture.dataRoot.appendingPathComponent(StoryboardTimingV1.currentPath)) == before)
        let restored = try await PipelineStoryboardEditor.undo(expectedFingerprint: reordered.fingerprint, editor: fixture.editor)
        #expect(restored.timing.shots.map(\.id) == original.timing.shots.map(\.id))
        let redone = try await PipelineStoryboardEditor.redo(expectedFingerprint: restored.fingerprint, editor: fixture.editor)
        #expect(redone.timing.shots.map(\.id) == reordered.timing.shots.map(\.id))
        #expect(redone.storyboard.header.revision > restored.storyboard.header.revision)
        _ = try await PipelineStoryboardEditor.undo(expectedFingerprint: redone.fingerprint, editor: fixture.editor)
        try await ProductionPlanningAcceptanceFixture.approve("storyboard", in: fixture)
    }
    @Test func rapidNativeUndoAndRedoSerializeRealWriterRevisions() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeScript()
        defer { fixture.document.close() }
        try await ProductionPlanningAcceptanceFixture.approve("script", in: fixture)
        _ = try await ProductionPlanningAcceptanceFixture.writeStoryboard(in: fixture)
        let original = try await ProductionPlanningAcceptanceFixture.attachSketches(in: fixture)
        let moved = try await PipelineStoryboardEditor.apply(.reorder(shotIDs: Array(original.timing.shots.map(\.id).reversed())),
            expectedFingerprint: original.fingerprint, editor: fixture.editor)
        let shot = try #require(moved.timing.shots.first)
        let moment = try #require(shot.moments.first)
        let edited = try await PipelineStoryboardEditor.apply(.setMoment(shotID: shot.id, momentID: moment.id,
            offsetTicks: moment.offsetTicks, intent: "Native second revision"), expectedFingerprint: moved.fingerprint, editor: fixture.editor)
        let manager = PipelineStoryboardEditor.undoManager(editor: fixture.editor)
        manager.undo()
        manager.undo()
        #expect(throws: PipelineStoryboardEditor.EditError.self) { try PipelineStoryboardEditor.requireAvailable(editor: fixture.editor) }
        let restored = try await PipelineStoryboardEditor.waitForPendingRestore(editor: fixture.editor)
        #expect(restored.timing.shots.map(\.id) == original.timing.shots.map(\.id))
        #expect(restored.timing.shots.flatMap(\.moments).map(\.intent) == original.timing.shots.flatMap(\.moments).map(\.intent))
        #expect(restored.sketchProblems.isEmpty)
        #expect(restored.timing.shots.flatMap(\.moments).map { $0.asset?.image } == original.timing.shots.flatMap(\.moments).map { $0.asset?.image })
        #expect(restored.storyboard.header.revision >= edited.storyboard.header.revision + 2)
        manager.redo()
        manager.redo()
        let redone = try await PipelineStoryboardEditor.waitForPendingRestore(editor: fixture.editor)
        #expect(redone.timing.shots.map(\.id) == edited.timing.shots.map(\.id))
        #expect(redone.timing.shots.flatMap(\.moments).map(\.intent) == edited.timing.shots.flatMap(\.moments).map(\.intent))
        #expect(redone.storyboard.header.revision >= restored.storyboard.header.revision + 2)
    }

    @Test func nativeStoryboardWindowRoutesItsActualUndoManagerAndPreservesDocumentUndoElsewhere() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeScript()
        defer { fixture.document.close(); fixture.editor.releaseWorkingCopy() }
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        let controller = EditorWindowController(editorViewModel: fixture.editor, window: window)
        let documentManager = try #require(fixture.document.undoManager)
        let storyboardManager = PipelineStoryboardEditor.undoManager(editor: fixture.editor)
        #expect(storyboardManager !== documentManager)
        fixture.editor.setWorkspaceFocus(.production)
        fixture.editor.productionSelectedPhase = "storyboard"
        fixture.editor.focusedPanel = .project
        let routedStoryboardManager = try #require(controller.windowWillReturnUndoManager(window))
        #expect(routedStoryboardManager === storyboardManager)
        fixture.editor.productionSelectedPhase = "shot_planning"
        let routedDocumentManager = try #require(controller.windowWillReturnUndoManager(window))
        #expect(routedDocumentManager === documentManager)
    }

}
