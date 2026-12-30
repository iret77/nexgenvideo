import AppKit
import Foundation
import NexGenEngine
import SwiftUI
import Testing
import Vision
@testable import NexGenVideo

@Suite("Generation batch consent and progress", .serialized)
@MainActor
struct GenerationBatchConsentTests {
    private func fixture(budget: Double? = nil) async throws -> (URL, EditorViewModel, GenerationBatch) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-batch-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: root)
        if let budget {
            let dataRoot = root.appendingPathComponent("pipeline")
            try FileManager.default.createDirectory(at: dataRoot, withIntermediateDirectories: true)
            try Data("project: demo\nmode: beat\n".utf8).write(to: dataRoot.appendingPathComponent(PipelineLayout.projectFile))
            try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: dataRoot)
            let brief = try Brief(project: "demo", generated: "2026-10-10", mission: .demo,
                targetPlatform: "web", aspectRatio: .landscape16x9, projectMode: "beat", budgetEur: budget,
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

    @Test func batchesWithoutStoryboardSketchesRevealTheirRequestPhase() async throws {
        let (root, _, fixtureBatch) = try await fixture()
        defer { cleanup(root) }
        let package = fixtureBatch.payload.items[0].package
        #expect(package.payload.generationInput.storyboardCompileReceipt == nil)
        for phase in ["references", "shotlist", nil] as [String?] {
            let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: package.payload.binding.projectKey, phase: phase,
                items: [.init(id: UUID().uuidString, purpose: "Location sheet", package: package)]))
            #expect(batch.resultSurfacePhase == phase)
        }
    }

    @Test func anOrdinaryPhaseApprovalNeverStartsABatchWithUnknownPrices() async throws {
        let (root, editor, original) = try await fixture(budget: 1)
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

    private func placeholders(_ item: GenerationBatch.Item, transaction: String) -> [MediaManifestEntry] {
        var input = item.package.payload.generationInput
        input.spendTransactionId = transaction
        input.generationPackageID = item.package.id
        let root = URL(fileURLWithPath: "/fixture.ngv")
        return (0..<item.package.payload.outputCount).map { index in
            MediaAsset(id: "output-\(item.id)-\(index)", url: root.appendingPathComponent(Project.mediaDirectoryName + "/fixture-\(index).png"),
                type: .image, name: item.purpose, duration: 1, generationInput: input).toManifestEntry(projectURL: root)
        }
    }

    /// The placed, visible probes of the rendered window; the probe of a row sits on that row's own text.
    private func probes(_ identifier: String, in window: NSWindow) -> [AppRelaunchClickProbeView] {
        window.contentView.map { AgentActivityColumnAcceptance.shown(in: $0, id: identifier) } ?? []
    }

    @Test func aRunningBatchNamesItsModelAndCountsCompletionOnce() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let coordinator = editor.generationBatchCoordinator
        coordinator.startsApprovedBatches = false
        let done = batch.payload.items[0], running = batch.payload.items[1]
        var journal = try GenerationBatchJournal(approving: batch, authorityID: "test-authority")
        for (item, transaction) in [(done, "done"), (running, "running")] {
            try journal.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: transaction,
                placeholders: placeholders(item, transaction: transaction), batch: batch)
            try journal.recordProviderRequest(itemID: item.id, transactionID: transaction, requestID: "provider-" + transaction)
        }
        try journal.finish(itemID: done.id, outputAssetIDs: placeholders(done, transaction: "done").map(\.id), batch: batch)
        coordinator.record(GenerationBatchStore.Snapshot(batch: batch, journal: journal))

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: GenerationBatchProgressView(editor: editor, batchID: batch.id)
            .environment(editor).environment(\.pipelineAcceptanceProbes, true))
        window.orderFront(nil)
        let model = ModelRegistry.displayName(for: done.package.payload.target.modelId)
        let provider = done.package.payload.target.provider.displayName
        let doneState = "generation-batch.state." + done.id, runningState = "generation-batch.state." + running.id
        for _ in 0..<200 where probes(doneState, in: window).isEmpty || probes(runningState, in: window).isEmpty {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(probes(doneState, in: window).map(\.acceptanceText) == ["complete"])
        #expect(probes(runningState, in: window).map(\.acceptanceText) == ["running"])
        let route = "generation-batch.route." + batch.id
        #expect(probes(route, in: window).map(\.acceptanceText) == [model + " · " + provider])
        let tiles = GenerationBatchPresentation(snapshot: try #require(coordinator.snapshots.first), facts: nil, progresses: true, library: []).tiles
        for (tile, item, state) in [(tiles[0], done, "Complete"), (tiles[1], running, "Running")] {
            #expect(tile.help.contains(item.purpose) && tile.help.contains(model) && tile.help.contains(provider) && tile.help.hasSuffix(state),
                "\(tile.help)")
        }
        // The summary "1 of 3 images" is shown once, as the label of the open batch, not again beside its tiles.
        #expect(probes("generation-batch.summary." + batch.id, in: window).map(\.acceptanceText) == ["1"])
        // A second count without a probe, or another total, shows only in the rendered pixels.
        let shown = try renderedText(in: try #require(window.contentView))
        #expect(shown.components(separatedBy: "of3").count == 2, "\(shown)")
    }

    /// Everything the view draws, read from its pixels without white space.
    private func renderedText(in view: NSView) throws -> String {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 3,
            pixelsHigh: Int(view.bounds.height) * 3, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let recognition = try NativeTextRecognition.recognize(try #require(bitmap.cgImage), correctingLanguage: false)
        return recognition.observations.compactMap { $0.topCandidates(1).first?.string }.joined()
            .filter { !$0.isWhitespace }
    }

    @Test func theCompactCardKeepsModelAndProviderBesideTheCost() async throws {
        let (root, _, batch) = try await fixture()
        defer { cleanup(root) }
        let projection = GenerationBatchReviewProjection(batch: batch, modelName: { _ in "Fixture image" })
        #expect(GenerationBatchCard.compactSubtitle(projection, totalEUR: nil) == "Fixture image · fal.ai API · Cost unknown · Provider charges apply")
        let priced = GenerationBatchCard.compactSubtitle(projection, totalEUR: 0.4)
        #expect(priced.hasPrefix("Fixture image · fal.ai API · Estimated total: "))
    }

    @Test func unknownCostsAreNamedOnceAndLongDescriptionsStayShort() async throws {
        let (root, editor, original) = try await fixture()
        defer { cleanup(root) }
        #expect(GenerationBatchCard.unknownCostLine(.init(batch: original), compact: false) == nil)
        let mixed = try await unpricedBatch(original, editor: editor)
        for compact in [true, false] {
            #expect(GenerationBatchCard.unknownCostLine(.init(batch: mixed), compact: compact)?.hasPrefix("Cost unknown for 1 of 3 requests.") == true)
        }
        let unpriced = try #require(mixed.payload.items.first { $0.package.payload.estimate == nil })
        let all = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: mixed.payload.projectKey, phase: nil, items: [unpriced]))
        #expect(GenerationBatchCard.unknownCostLine(.init(batch: all), compact: false)?.hasPrefix("Cost unknown. ") == true)
        #expect(GenerationBatchCard.unknownCostLine(.init(batch: all), compact: true) == nil)
        #expect(GenerationBatchCard.purposeLines(isExpanded: false) == 2)
        #expect(GenerationBatchCard.purposeLines(isExpanded: true) == nil)
    }

    @Test func theCompactCardShowsItsModelProviderAndCostLine() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let coordinator = editor.generationBatchCoordinator
        coordinator.startsApprovedBatches = false
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        _ = try editor.agentService.presentGenerationBatch(batch, recoveries: recoveries, origin: .direct, editor: editor)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: GenerationBatchCard(editor: editor, runtimeEvidenceEnabled: true)
            .environment(editor).environment(\.productionDecisionCompact, true))
        window.orderFront(nil)
        for _ in 0..<200 where probes("generation-batch.cost", in: window).isEmpty {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let pending = try #require(coordinator.pending)
        #expect(probes("generation-batch.cost", in: window).map(\.acceptanceText)
            == [GenerationBatchCard.compactSubtitle(GenerationBatchReviewProjection(batch: pending), totalEUR: pending.totalEUR)])
    }
}
