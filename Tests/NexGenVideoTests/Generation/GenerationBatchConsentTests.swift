import AppKit
import Foundation
import NexGenEngine
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Generation batch consent and progress", .serialized)
@MainActor
struct GenerationBatchConsentTests {
    private func fixture(stop: Double? = nil) async throws -> (URL, EditorViewModel, GenerationBatch) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-batch-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: root)
        if let stop {
            let dataRoot = root.appendingPathComponent("pipeline")
            try FileManager.default.createDirectory(at: dataRoot, withIntermediateDirectories: true)
            try Data("project: demo\nmode: beat\n".utf8).write(to: dataRoot.appendingPathComponent(PipelineLayout.projectFile))
            let brief = try Brief(project: "demo", generated: "2026-10-10", mission: .demo,
                targetPlatform: "web", aspectRatio: .landscape16x9, projectMode: "beat", budgetStopEur: stop,
                conceptType: .abstract, visualMedium: .liveActionRealistic, figures: .none, lyricsIntegration: .ignored)
            try YAMLArtifactStore(dataRoot: dataRoot).save(brief, to: PipelineLayout.briefFile)
        }
        let editor = EditorViewModel()
        editor.projectURL = root
        let (generation, package) = try await GenerationPackageFixture.prepare(editor: editor)
        let references = try #require(generation.references)
        try await GenerationPackageInputs.persist(package: package, snapshot: references, editor: editor)
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: package.payload.binding.projectKey,
            phase: nil, items: (0..<3).map { index in
                .init(id: UUID().uuidString, purpose: "Character view \(index + 1)", package: package)
            }))
        return (root, editor, batch)
    }

    private func cleanup(_ root: URL) {
        if let projectKey = ProjectIdentity.existingUUID(for: root),
           let authority = try? GenerationExecutionAuthorityStore.live(),
           let records = try? authority.all(projectKey: projectKey) {
            for record in records { try? authority.removeForTesting(projectKey: projectKey, batchID: record.batch.id) }
        }
        if let key = ProjectIdentity.existingKey(for: root) { ProjectWorkingCopy.discard(key: key) }
        try? FileManager.default.removeItem(at: root)
    }

    private func unpricedBatch(_ original: GenerationBatch, editor: EditorViewModel) async throws -> GenerationBatch {
        let item = original.payload.items[0]
        let package = try item.package.replacingPricing(estimate: nil, failure: .init(
            reason: .unsupportedCombination, provider: item.package.payload.target.provider,
            endpoint: item.package.payload.target.endpoint, detail: "No supported estimate"))
        let inputs = try await GenerationPackageInputs.restore(package: item.package, editor: editor)
        try await GenerationPackageInputs.persist(package: package, snapshot: inputs, editor: editor)
        return try original.replacingPackage(itemID: item.id, with: package)
    }

    @Test func anOrdinaryPhaseApprovalNeverStartsABatchWithUnknownPrices() async throws {
        let (root, editor, original) = try await fixture(stop: 1)
        defer { cleanup(root) }
        let coordinator = editor.generationBatchCoordinator
        coordinator.startsApprovedBatches = false
        let home = try #require(editor.workingRoot)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        try YAMLArtifactStore(dataRoot: dataRoot).save(
            Gates(project: "demo", gates: ["brief": Gate(approved: true), "frames": Gate()]), to: PipelineLayout.gatesFile)
        let source = try await unpricedBatch(original, editor: editor)
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: source.payload.projectKey,
            phase: "frames", items: source.payload.items))
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        _ = try #require(editor.phaseSpendApproval.grant(phase: "frames", editor: editor))
        _ = try editor.agentService.presentGenerationBatch(batch, recoveries: recoveries, origin: .direct, editor: editor)
        for _ in 0..<100 where coordinator.autoApprovingPhase != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(coordinator.pending?.id == batch.id)
        #expect(try GenerationBatchStore.all(home: home).isEmpty)

        await coordinator.approveForPhase(editor: editor, expectedBatchID: batch.id)
        #expect(coordinator.pending == nil)
        #expect(editor.phaseSpendApproval.current?.coversUnknownPrices == true)
        #expect(try GenerationBatchStore.all(home: home).map(\.batch.id) == [batch.id])
    }

    @Test func aRunningBatchNamesItsModelAndCountsCompletionOnce() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let coordinator = editor.generationBatchCoordinator
        coordinator.startsApprovedBatches = false
        coordinator.record(try await GenerationBatchStore.approve(batch, editor: editor))
        let item = try #require(batch.payload.items.first)
        let line = GenerationBatchProgressView.line(for: item, state: .running)
        #expect(line.contains(ModelRegistry.displayName(for: item.package.payload.target.modelId)))
        #expect(line.contains(item.package.payload.target.provider.displayName))

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: GenerationBatchProgressView(editor: editor, batchID: batch.id)
            .environment(editor).environment(\.pipelineAcceptanceProbes, true))
        window.orderFront(nil)
        func probes(_ identifier: String) -> Int {
            var pending = [window.contentView].compactMap { $0 }, count = 0
            while let view = pending.popLast() {
                if (view as? AppRelaunchClickProbeView)?.identifier?.rawValue == identifier { count += 1 }
                pending += view.subviews
            }
            return count
        }
        for _ in 0..<200 where probes("generation-batch.state." + item.id) == 0 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(probes("generation-batch.state." + item.id) == 1)
        #expect(probes("generation-batch.summary." + batch.id) == 1)
    }
}
