import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Canonical Ledger transactions and native history")
struct PipelineLedgerWriterTests {
    @Test func lockedRemovalPreservesActualBytesAndReconciliationKeepsSourceAndOtherObjects() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeBible()
        defer { context.document.close() }
        let target: [String: Any] = ["kind": "film", "key": "lighting"]
        try await ProductionPlanningAcceptanceFixture.run("set_ledger_attribute", args: target.merging([
            "tag": "Hard side light", "directive": "Leave the opposite wall dark.", "source": "Actual director note", "locked": true]) { _, new in new }, in: context)
        let set = try answer(await ProductionPlanningAcceptanceFixture.run("set_ledger_attribute", args: ["kind": "look", "key": "palette", "tag": "Pale walls"], in: context))
        #expect(set["tag"] as? String == "Pale walls")
        #expect(set["directive"] as? String == "Pale walls")
        #expect(set["locked"] as? Bool == false)
        let locked = try answer(await ProductionPlanningAcceptanceFixture.run("lock_ledger_attribute", args: ["kind": "look", "key": "palette"], in: context))
        #expect(locked["locked"] as? Bool == true)
        let before = try Data(contentsOf: context.dataRoot.appendingPathComponent(PipelineLayout.ledgerFile))
        let refused = await context.executor.execute(name: "remove_ledger_attribute", args: target)
        #expect(refused.isError)
        #expect(refused.content.contains { if case .text(let text) = $0 { text.contains("attributeLocked") } else { false } })
        #expect(try Data(contentsOf: context.dataRoot.appendingPathComponent(PipelineLayout.ledgerFile)) == before)
        try await ProductionPlanningAcceptanceFixture.run("lock_ledger_attribute", args: target.merging(["locked": false]) { _, new in new }, in: context)
        try await ProductionPlanningAcceptanceFixture.run("set_ledger_attribute", args: target.merging([
            "tag": "Warm side light", "directive": "Keep warm light on one side.", "source": "Actual revised note"]) { _, new in new }, in: context)
        let ledger = try YAMLArtifactStore(dataRoot: context.dataRoot).load(Ledger.self, at: PipelineLayout.ledgerFile)
        #expect(ledger.objects["film"]?.count == 1)
        #expect(ledger.objects["film"]?["lighting"]?.source == "Actual revised note")
        #expect(ledger.objects["film"]?["lighting"]?.locked == false)
        #expect(ledger.objects["look"]?["palette"]?.tag == "Pale walls")
        #expect(ledger.objects["look"]?["palette"]?.locked == true)
        let removed = try answer(await ProductionPlanningAcceptanceFixture.run("remove_ledger_attribute", args: target, in: context))
        #expect(removed["removed"] as? Bool == true)
        let remaining = try YAMLArtifactStore(dataRoot: context.dataRoot).load(Ledger.self, at: PipelineLayout.ledgerFile)
        #expect(remaining.objects["film"] == nil)
        #expect(remaining.objects["look"]?["palette"]?.tag == "Pale walls")
        let read = try answer(await ProductionPlanningAcceptanceFixture.run("get_ledger", args: [:], in: context))
        #expect(read["schema"] as? String == "ledger/v1")
        let objects = try #require(read["objects"] as? [String: Any])
        #expect(objects["film"] == nil)
        #expect(objects["look"] != nil)
    }

    private func answer(_ text: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func savedProjectPathWritesTheOpenWorkingCopy() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeBible()
        defer { context.document.close() }
        let saved = try #require(DataRootResolver.dataRoot(of: context.packageURL))
        let savedLedger = saved.appendingPathComponent(PipelineLayout.ledgerFile)
        let before = try? Data(contentsOf: savedLedger)
        try await ProductionPlanningAcceptanceFixture.run("set_ledger_attribute", args: [
            "project_dir": saved.path, "kind": "look", "key": "palette", "tag": "working only"], in: context)
        let ledger = try YAMLArtifactStore(dataRoot: context.dataRoot).load(Ledger.self, at: PipelineLayout.ledgerFile)
        #expect(ledger.objects["look"]?["palette"]?.tag == "working only")
        #expect((try? Data(contentsOf: savedLedger)) == before)
    }

    @Test func rejectedOrCorruptLedgerWritesNothing() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeBible()
        defer { context.document.close() }
        let ledgerURL = context.dataRoot.appendingPathComponent(PipelineLayout.ledgerFile)
        let gatesURL = context.dataRoot.appendingPathComponent(PipelineLayout.gatesFile)
        try YAMLArtifactStore(dataRoot: context.dataRoot).save(Ledger(), to: PipelineLayout.ledgerFile)
        let ledgerBefore = try Data(contentsOf: ledgerURL), gatesBefore = try Data(contentsOf: gatesURL)
        let manager = try #require(context.editor.undoManager)
        manager.removeAllActions()
        let rejected = await context.executor.execute(name: "set_ledger_attribute", args: [
            "kind": "character", "key": "wardrobe", "tag": "red jacket"])
        #expect(rejected.isError)
        let message = rejected.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
        #expect(message.contains("Ledger update rejected:"))
        #expect(message.contains("missingObjectId"))
        #expect(message.contains("character"))
        #expect(try Data(contentsOf: ledgerURL) == ledgerBefore)
        #expect(try Data(contentsOf: gatesURL) == gatesBefore)
        #expect(!manager.canUndo)

        let corrupt = Data("objects: [broken".utf8)
        try corrupt.write(to: ledgerURL)
        let refused = await context.executor.execute(name: "set_ledger_attribute", args: [
            "kind": "look", "key": "palette", "tag": "warm amber"])
        #expect(refused.isError)
        #expect(!manager.canUndo)
        #expect(try Data(contentsOf: ledgerURL) == corrupt)
    }

    @Test func nativeUndoRedoRestoresWholeLedgerAfterToolLeaseEnds() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeBible()
        defer { context.document.close() }
        let manager = try #require(context.editor.undoManager)
        manager.removeAllActions(); manager.groupsByEvent = false
        #expect(manager.groupingLevel == 0 && !manager.canUndo)
        let target: [String: Any] = ["kind": "film", "key": "lighting", "tag": "Side light", "source": "Director", "directive": "One side only"]
        try await ProductionPlanningAcceptanceFixture.run("set_ledger_attribute", args: target, in: context)
        let original = try YAMLArtifactStore(dataRoot: context.dataRoot).load(Ledger.self, at: PipelineLayout.ledgerFile)
        try await ProductionPlanningAcceptanceFixture.run("lock_ledger_attribute", args: ["kind": "film", "key": "lighting", "locked": true], in: context)
        let locked = try YAMLArtifactStore(dataRoot: context.dataRoot).load(Ledger.self, at: PipelineLayout.ledgerFile)
        #expect(original.objects["film"]?["lighting"]?.locked == false)
        #expect(locked.objects["film"]?["lighting"]?.locked == true)
        #expect(manager.groupingLevel == 0 && manager.canUndo)
        manager.undo()
        #expect(try await PipelineLedgerWriter.waitForPendingNativeRestore(editor: context.editor) == original)
        #expect(manager.groupingLevel == 0 && manager.canUndo && manager.canRedo)
        manager.redo()
        #expect(try await PipelineLedgerWriter.waitForPendingNativeRestore(editor: context.editor) == locked)
        #expect(manager.groupingLevel == 0 && manager.canUndo && !manager.canRedo)
        let access = try PipelineNativeEditAccess(editor: context.editor, label: "Ledger publication Undo regression")
        let transaction = try PipelineLedgerWriter.ToolTransaction(editor: context.editor, dataRoot: context.dataRoot,
            declaration: access.declaration, lease: access.lease)
        var finished = false
        defer { if !finished { access.end(editor: context.editor); transaction.finish() } }
        _ = try await PipelineLedgerWriter.mutate(dataRoot: context.dataRoot, editor: context.editor, transaction: transaction) {
            try setLocked(&$0, kind: .film, key: "lighting", locked: false)
        }
        #expect(context.editor.pipelinePhaseRunCoordinator.holdsMutation(projectRoot: access.root, id: access.lease))
        let stagingPrefix = ".pipeline-transaction-" + access.home.lastPathComponent + "-"
        #expect(try FileManager.default.contentsOfDirectory(atPath: access.home.deletingLastPathComponent().path)
            .allSatisfy { !$0.hasPrefix(stagingPrefix) })
        manager.undo()
        access.end(editor: context.editor)
        transaction.finish(); finished = true
        #expect(try await PipelineLedgerWriter.waitForPendingNativeRestore(editor: context.editor) == locked)
        #expect(manager.groupingLevel == 0 && manager.canRedo)
    }

    @Test func nativeUndoRejectsChangedLedgerInsteadOfBlindYamlRestore() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeBible()
        defer { context.document.close() }
        try await ProductionPlanningAcceptanceFixture.run("set_ledger_attribute", args: ["kind": "film", "key": "lighting", "tag": "Side light"], in: context)
        var external = try YAMLArtifactStore(dataRoot: context.dataRoot).load(Ledger.self, at: PipelineLayout.ledgerFile)
        external.objects["film"]?["lighting"]?.tag = "Changed outside the captured native revision"
        try YAMLArtifactStore(dataRoot: context.dataRoot).save(external, to: PipelineLayout.ledgerFile)
        let bytes = try Data(contentsOf: context.dataRoot.appendingPathComponent(PipelineLayout.ledgerFile))
        let manager = try #require(context.editor.undoManager)
        manager.undo()
        await #expect(throws: (any Error).self) { try await PipelineLedgerWriter.waitForPendingNativeRestore(editor: context.editor) }
        #expect(try Data(contentsOf: context.dataRoot.appendingPathComponent(PipelineLayout.ledgerFile)) == bytes)
        #expect(context.editor.mediaPanelToast != nil)
    }

    @Test func expiredBorrowedLeaseCannotPublishLedgerBytes() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeBible()
        defer { context.document.close() }
        let access = try PipelineNativeEditAccess(editor: context.editor, label: "Ledger stale lease regression")
        let transaction = try PipelineLedgerWriter.ToolTransaction(editor: context.editor, dataRoot: context.dataRoot,
            declaration: access.declaration, lease: access.lease)
        defer { transaction.finish() }
        let path = context.dataRoot.appendingPathComponent(PipelineLayout.ledgerFile)
        let before = try? Data(contentsOf: path)
        access.end(editor: context.editor)
        await #expect(throws: (any Error).self) {
            try await PipelineLedgerWriter.mutate(dataRoot: context.dataRoot, editor: context.editor, transaction: transaction) {
                try setAttribute(&$0, kind: .film, key: "lighting", tag: "Must not publish")
            }
        }
        #expect((try? Data(contentsOf: path)) == before)
    }
}
