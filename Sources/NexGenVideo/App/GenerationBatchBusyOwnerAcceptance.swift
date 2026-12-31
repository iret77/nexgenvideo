import AppKit
import Foundation
import NexGenEngine

@MainActor
enum GenerationBatchBusyOwnerAcceptance {
    @MainActor
    private final class CatalogBarrier {
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var released = false
        private(set) var started = false
        private(set) var resumed = false
        private(set) var waiterCount = 0

        func wait() async {
            started = true
            waiterCount += 1
            if !released {
                await withCheckedContinuation { continuations.append($0) }
            }
            resumed = true
        }

        func release() {
            released = true
            let waiting = continuations
            continuations.removeAll()
            waiting.forEach { $0.resume() }
        }
    }

    static func generateFrame(shotID: String, role: String, image: Data,
        context: ProductionPlanningAcceptanceFixture.Context, generation: ProductionV2GenerationAcceptance,
        driver: ProductionVisualSourcesDriver) async throws -> PipelineProductionFrameCandidates.Item {
        guard WorkspaceUIAcceptance.isRequested, let home = context.editor.workingRoot else {
            throw GateBlocked("The isolated native batch acceptance process is required.")
        }
        let editor = context.editor, coordinator = editor.generationBatchCoordinator
        let originalReadiness = coordinator.catalogReadiness
        let barrier = CatalogBarrier()
        var approvedID: String?
        var armedBatchID: String?
        var completed = false
        defer {
            if !completed, let batchID = approvedID ?? armedBatchID,
               let actual = try? GenerationBatchStore.load(id: batchID, home: home), actual.authorityAvailable {
                coordinator.cancelRemaining(batchID: batchID, editor: editor)
            }
            coordinator.catalogReadiness = originalReadiness
            barrier.release()
        }
        let item = try await ProductionFramesOwnerAcceptance.generate(shotID: shotID, role: role, image: image,
            context: context, generation: generation, driver: driver, afterBatchApproval: { batchID in
                approvedID = batchID
                try await driver.wait("approved batch reached actual catalog barrier") {
                    barrier.started && coordinator.activeBatchID == batchID
                }
                let activeBatchBeforeRelease = coordinator.activeBatchID
                let approved = try GenerationBatchStore.load(id: batchID, home: home)
                guard approved.authorityAvailable, approved.journal.executions.allSatisfy({ $0.state == .queued }),
                      MusicvideoGenerationHTTP.requests.isEmpty else { throw GateBlocked("The approved requests were sent before the host lease check.") }
                let spendBefore = editor.generationLog.spendEvents
                guard let lease = editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: context.dataRoot, label: "Isolated competing native edit") else {
                    throw GateBlocked("The actual competing mutation lease is unavailable.")
                }
                var holdsLease = true
                defer { if holdsLease { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: context.dataRoot, id: lease) } }
                coordinator.catalogReadiness = originalReadiness
                barrier.release()
                try await driver.wait("batch paused without a provider submission") {
                    barrier.resumed && coordinator.activeBatchID == nil
                        && coordinator.pausedBatches[batchID]?.reason == .hostBusy
                }
                guard let pause = coordinator.pausedBatches[batchID],
                      pause.detail == "Isolated competing native edit" else { throw GateBlocked("The batch did not pause for this actual native lease.") }
                let paused = try GenerationBatchStore.load(id: batchID, home: home)
                let approvedBytes = try GenerationPackageV1.canonicalData(approved.journal)
                let pausedBytes = try GenerationPackageV1.canonicalData(paused.journal)
                guard paused == approved, pausedBytes == approvedBytes, editor.generationLog.spendEvents == spendBefore,
                      MusicvideoGenerationHTTP.requests.isEmpty else { throw GateBlocked("A busy host changed the approved execution or submitted provider work.") }
                let control = "generation-batch.continue." + batchID
                // The dock offers Continue as well; this check uses the "Generation batches" history of the AI activity panel.
                try await driver.wait("paused batch listed in the generation history") {
                    historySnapshots(editor).contains { $0.batch.id == batchID }
                }
                let rows = historyRows(editor)
                guard Set(rows).count == rows.count else { throw GateBlocked("Two rows of the batch history share one identity.") }
                try await driver.realizeLazyControl(control, order: rows, in: driver.window, verifyOrder: true)
                let label = "Isolated competing native edit"
                // An agent stream also disables Continue; it may end only if it does not wait for this lease.
                guard editor.pipelinePhaseRunCoordinator.holdsMutation(projectRoot: context.dataRoot, id: lease),
                      editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: context.dataRoot) == label,
                      !awaitsToolResult(editor.agentService) else {
                    throw GateBlocked("The agent stream depends on the competing lease, so the busy sample cannot be isolated.")
                }
                do {
                    try await driver.wait("busy Continue is disabled by the lease alone") {
                        !editor.agentService.isStreaming && driver.state(control, in: driver.window) == false
                    }
                } catch {
                    // A stream that asks for the lease after the check above never ends; its last block names the reason.
                    try? driver.observe("agent stream while the lease is held", fields: ["streaming": editor.agentService.isStreaming,
                        "awaitsToolResult": awaitsToolResult(editor.agentService), "lastBlock": lastBlock(editor.agentService)])
                    throw error
                }
                let busyState = driver.state(control, in: driver.window)
                let busyStreaming = editor.agentService.isStreaming
                try await driver.reveal(control, in: driver.window)
                try driver.capture("batch-paused-host-busy", target: driver.window)
                editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: context.dataRoot, id: lease)
                holdsLease = false
                // Continue is also unavailable while an agent stream runs, such as the answer sent after batch approval.
                try await driver.wait("idle Continue is enabled") {
                    !editor.agentService.isStreaming && driver.state(control, in: driver.window) == true
                }
                let idleState = driver.state(control, in: driver.window)
                let idleStreaming = editor.agentService.isStreaming
                try await Task.sleep(for: .milliseconds(250))
                guard coordinator.activeBatchID == nil, MusicvideoGenerationHTTP.requests.isEmpty,
                      try GenerationBatchStore.load(id: batchID, home: home) == approved else {
                    throw GateBlocked("Releasing the competing lease automatically submitted the batch.")
                }
                try driver.capture("batch-paused-host-idle", target: driver.window)
                try save(approvedBytes, name: "journal-approved.json", driver: driver)
                try save(pausedBytes, name: "journal-paused.json", driver: driver)
                let batchBytes = try GenerationPackageV1.canonicalData(approved.batch)
                try save(batchBytes, name: "batch.json", driver: driver)
                try driver.record("approved batch paused by competing host lease", fields: ["batchID": batchID,
                    "batchSHA256": FileDigest.sha256(of: batchBytes),
                    "journalSHA256": FileDigest.sha256(of: approvedBytes), "pausedSHA256": FileDigest.sha256(of: pausedBytes),
                    "requestCountBeforeContinue": MusicvideoGenerationHTTP.requests.count,
                    "spendEventCountBefore": spendBefore.count, "spendEventCountPaused": editor.generationLog.spendEvents.count,
                    "continueEnabledWhileBusy": busyState ?? true, "continueEnabledWhenIdle": idleState ?? false,
                    "agentStreamingWhileBusy": busyStreaming, "agentStreamingWhenIdle": idleStreaming,
                    "activeBatchBeforeRelease": activeBatchBeforeRelease ?? "", "catalogBarrierResumed": barrier.resumed,
                    "catalogWaiterCount": barrier.waiterCount, "pauseReason": pause.reason.rawValue,
                    "pauseLabel": pause.detail, "idleSettleMilliseconds": 250,
                    "liveProvider": false, "fault": "actual host mutation lease held after real native approval"])
                try await driver.click(control, in: driver.window)
            }, beforeBatchApproval: { batchID in
                armedBatchID = batchID
                coordinator.catalogReadiness = { await barrier.wait() }
            })
        guard let batchID = approvedID else { throw GateBlocked("The real native batch approval was not observed.") }
        let complete = try GenerationBatchStore.load(id: batchID, home: home)
        guard complete.authorityAvailable, complete.journal.executions.count == 1,
              complete.journal.executions[0].state == .complete,
              complete.journal.executions[0].outputAssetIDs == [item.candidate.receipt.generation.assetID] else {
            throw GateBlocked("The explicitly continued request did not produce its exact canonical frame.")
        }
        try save(GenerationPackageV1.canonicalData(complete.journal), name: "journal-complete.json", driver: driver)
        let requests = try MusicvideoGenerationHTTP.requests.enumerated().map { index, request in
            let filename = "request-\(index).bin"
            try save(request.body, name: filename, driver: driver)
            return ["method": request.method, "url": request.url,
                "bodySHA256": FileDigest.sha256(of: request.body), "bodyFile": filename]
        }
        try save(GenerationPackageV1.canonicalData(requests), name: "requests.json", driver: driver)
        try driver.record("approved batch explicitly continued", fields: ["batchID": batchID,
            "candidateID": item.id, "assetID": item.candidate.receipt.generation.assetID,
            "outputSHA256": item.candidate.usage.outputSHA256, "liveProvider": false])
        try await inspectTile(of: item.candidate.receipt.generation.assetID, purpose: complete.batch.payload.items[0].purpose,
            editor: editor, driver: driver)
        completed = true
        return item
    }

    /// The finished picture's tile by keyboard: it opens the viewer, takes the focus back and speaks its request.
    private static func inspectTile(of assetID: String, purpose: String, editor: EditorViewModel,
                                    driver: ProductionVisualSourcesDriver) async throws {
        let window = driver.window, tile = "generation-batch.open." + assetID
        guard let imageID = editor.mediaAssets.first(where: { $0.id == assetID }).flatMap({ editor.mediaViewerImage($0) })?.id else {
            throw GateBlocked("The finished picture is not in the media library.")
        }
        func viewerShows() -> Bool {
            driver.state("production.image.rendered", in: window) == true
                && driver.text("production.image.rendered", in: window)?.hasPrefix(imageID + "|") == true
        }
        try await driver.reveal(tile, in: window)
        try await driver.click(tile, in: window)
        try await driver.wait("batch picture opened") { viewerShows() }
        try await driver.click("production.image.back", in: window)
        try await driver.wait("focus returns to the batch picture") {
            driver.state("production.image.rendered", in: window) != true && editor.focusedImageThumbnail != nil
        }
        let focus = editor.focusedImageThumbnail
        for (code, characters) in [(UInt16(36), "\r"), (UInt16(49), " ")] {
            try driver.pressKey(code, characters: characters, in: window)
            try await driver.wait("batch picture opened by keyboard") { viewerShows() }
            try driver.pressKey(53, characters: "\u{1b}", in: window)
            try await driver.wait("focus returns to the same batch picture") {
                driver.state("production.image.rendered", in: window) != true && editor.focusedImageThumbnail == focus
            }
        }
        try await tab("Tab leaves the batch picture", in: window, driver: driver) { editor.focusedImageThumbnail == nil }
        try await tab("Shift-Tab returns to the batch picture", back: true, in: window, driver: driver) { editor.focusedImageThumbnail == focus }
        let deadline = ProcessInfo.processInfo.systemUptime + 10 * NativeAcceptancePatience.factor
        var spoken: [String] = []
        repeat {
            try Task.checkCancellation()
            if let snapshot = await driver.publicAccessibility(of: window).snapshot, NativeButtonAccessibility.qualified(snapshot) {
                spoken = ProductionImageViewerAcceptance.labels(of: tile, in: snapshot, driver: driver, window: window)
                if spoken.count == 1, spoken[0].contains(purpose) { break }
            }
            try await Task.sleep(for: .milliseconds(50))
        } while ProcessInfo.processInfo.systemUptime < deadline
        guard spoken.count == 1, spoken[0].contains(purpose) else {
            try? driver.observe("batch picture spoken label at timeout", fields: ["labels": spoken])
            throw GateBlocked("The batch picture does not speak its own request.")
        }
        try driver.capture("batch-picture-focus", target: window)
        try driver.record("batch picture by keyboard", fields: ["assetID": assetID, "spokenLabel": spoken[0], "openedWith": ["click", "return", "space"],
            "focusReturned": true, "tabAndBack": true])
    }

    /// One Tab moves the focus on; the record names the owner when it does not.
    static func tab(_ label: String, back: Bool = false, in window: NSWindow, driver: ProductionVisualSourcesDriver,
                    until reached: () -> Bool) async throws {
        try driver.pressKey(48, characters: back ? "\u{19}" : "\t", modifiers: back ? .shift : [], in: window)
        let deadline = ProcessInfo.processInfo.systemUptime + NativeAcceptancePatience.factor
        while !reached(), ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try driver.observe("tab stop", fields: ["label": label, "reached": reached(),
            "fullKeyboardAccess": NSApp.isFullKeyboardAccessEnabled, "firstResponder": String(describing: window.firstResponder)])
        try await driver.wait(label, reached)
    }

    // The same project-filtered snapshots, newest first, that the activity panel's batch history renders.
    private static func historySnapshots(_ editor: EditorViewModel) -> [GenerationBatchStore.Snapshot] {
        editor.generationBatchCoordinator.snapshots.filter { $0.batch.payload.projectKey == editor.projectId }.reversed()
    }

    // Every probed row of the activity's scroll in reading order: last result, batches, earlier results. A closed or omitted row is skipped.
    private static func historyRows(_ editor: EditorViewModel) -> [String] {
        let batches = historySnapshots(editor).flatMap { snapshot -> [String] in
            let id = snapshot.batch.id
            let controls = ["row", "authority-missing", "paused", "continue", "resume", "cancel-remaining"].map { "generation-batch.\($0).\(id)" }
            let states = snapshot.batch.payload.items.map { "generation-batch.state.\($0.id)" }
            return controls + states + ["generation-batch.summary.\(id)"]
        }
        let earlier = editor.agentService.transcript.finishedResults.map { "agent.earlier.\($0.message.id.uuidString)" }
        return ["agent.result.title"] + batches + earlier
    }

    private static func awaitsToolResult(_ service: AgentService) -> Bool {
        guard service.isStreaming, let last = service.messages.last, last.role == .assistant else { return false }
        return last.blocks.contains { block in
            if case .toolUse = block { return true }
            return false
        }
    }

    private static func lastBlock(_ service: AgentService) -> String {
        switch service.messages.last?.blocks.last {
        case .toolUse(_, let name, _)?: "tool call " + name
        case .toolResult?: "tool result"
        case .text?: "text"
        case nil: "none"
        default: "other"
        }
    }

    private static func save(_ data: Data, name: String, driver: ProductionVisualSourcesDriver) throws {
        let directory = driver.output.appendingPathComponent("batch-busy-evidence")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}
