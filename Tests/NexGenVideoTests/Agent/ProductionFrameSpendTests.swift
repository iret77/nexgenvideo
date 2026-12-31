import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// A real Frames phase under a spending approval, counted at the isolated HTTP provider.
@MainActor
@Suite("Production frames, free images and frame upscales before money is spent", .serialized)
struct ProductionFrameSpendTests {
    private typealias Fixture = ProductionPlanningAcceptanceFixture
    private static let imageModel = "fal-ai/gemini-25-flash-image/edit"
    private static let upscaler = "fal-ai/clarity-upscaler"

    private func framesProject() async throws -> (context: Fixture.Context, simulator: OwnerFlowData.Simulator) {
        let live = FalModelRegistry.liveEntries(availableModelIds: [Self.imageModel])
        // Package checks resolve the frame model through the shared catalog.
        let route = try OwnerFlowData.Route(catalog: .shared)
        ModelCatalog.shared.applyDiscovered(live, for: .fal)
        var ready = false
        defer { if !ready { ModelCatalog.shared.setDiscovered([:]) } }
        let original = try await Fixture.makePromotion(withLookObligation: true, presentation: .editorSession,
            knowledge: .v3_6_0)
        defer { if !ready { original.document.close() } }
        let simulator = OwnerFlowData.Simulator(route: route)
        simulator.configure(editor: original.editor)
        let context = Fixture.Context(document: original.document, packageURL: original.packageURL, dataRoot: original.dataRoot,
            executor: route.executor(editor: original.editor), presentation: .editorSession)
        try await Fixture.approve("shotlist", in: context)
        try await Fixture.prepareImportedSanity(in: context)
        try await Fixture.approve("sanity", in: context)
        try await Fixture.run("run_phase", args: ["phase": "frames"], in: context)
        _ = try #require(context.editor.phaseSpendApproval.grant(phase: "frames", editor: context.editor, coversUnknownPrices: true))
        ready = true
        return (context, simulator)
    }

    private func object(_ tool: String, _ args: [String: Any], in context: Fixture.Context) async throws -> [String: Any] {
        let text = try await Fixture.run(tool, args: args, in: context)
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func batch(_ request: [String: Any], purpose: String, in context: Fixture.Context) async -> ToolResult {
        await context.executor.execute(name: "prepare_generation_batch", args: ["requestID": UUID().uuidString,
            "items": [["tool": "generate_image", "title": purpose, "purpose": purpose, "request": request]]])
    }

    /// An upscale of an upscale of an upscale …: the generated frame comes first, then every step in order.
    private func expectUpscaleHistory(original: PipelineProductionFrameCandidates.Candidate) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upscales-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var frames = [original]
        for _ in 0..<40 {
            let previous = frames[frames.count - 1], reference = try PipelineProductionFrameCandidates.reference(previous)
            let url = root.appendingPathComponent(reference.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PlanningWriterIO.json(previous).write(to: url)
            var receipt = previous.receipt
            receipt.upscaleSource = reference
            frames.append(.init(receipt: receipt, usage: previous.usage))
        }
        let history = try PipelineProductionFrameUpscale.history(of: frames[40], dataRoot: root)
        #expect(history.generated == original)
        #expect(history.upscales.map(\.original) == Array(frames.dropLast()))
        #expect(history.upscales.map(\.upscaled) == Array(frames.dropFirst()))
        let oldest = try #require(history.upscales.first).source
        try Data("{}".utf8).write(to: root.appendingPathComponent(oldest.path))
        #expect(throws: (any Error).self) { try PipelineProductionFrameUpscale.history(of: frames[40], dataRoot: root) }
    }

    private var submissions: Int {
        MusicvideoGenerationHTTP.requests.filter { $0.method == "POST" && $0.url.hasPrefix("https://queue.fal.run/") }.count
    }

    /// The output of the one batch that started without a card.
    private func finishedOutput(_ editor: EditorViewModel, known: Set<String>) async throws -> String {
        let home = try #require(editor.workingRoot), clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(60))
        while clock.now < deadline {
            if editor.generationBatchCoordinator.activeBatchID == nil, editor.generationBatchCoordinator.autoApprovingPhase == nil,
               let stored = try GenerationBatchStore.all(home: home).first(where: { !known.contains($0.batch.id) }),
               let execution = stored.journal.executions.first, [.complete, .blocked, .failed, .canceled].contains(execution.state) {
                try #require(execution.state == .complete, "\(execution.detail ?? "no detail")")
                return try #require(execution.outputAssetIDs.first)
            }
            try await clock.sleep(for: .milliseconds(50))
        }
        throw GateBlocked(editor.generationBatchCoordinator.error ?? "The batch did not finish.")
    }

    @Test func framesRunUnderThePhaseApprovalFreeImagesAskAndUpscalesKeepTheirSource() async throws {
        let (context, simulator) = try await framesProject()
        let editor = context.editor, root = context.dataRoot, service = editor.agentService
        defer { context.document.close(); simulator.close(); ModelCatalog.shared.setDiscovered([:]) }
        let home = try #require(editor.workingRoot)
        let pending = try await object("next_render_shot", ["phase": "frames"], in: context)
        let shotID = try #require(pending["shot_id"] as? String), role = try #require(pending["role"] as? String)
        // The exact intent alone already says which boundary it is.
        let visualPrompt = try #require(pending["visual_prompt"] as? String)
        #expect(try PromptCompiler.boundaryRole(intent: visualPrompt, requestedRole: nil, shotId: shotID, modality: .image, editor: editor) == role)
        let compiled = try await object("compile_prompt", ["intent": try #require(pending["visual_prompt"]), "shotId": shotID,
            "model": Self.imageModel, "frameRole": role], in: context)
        let frame: [String: Any] = ["prompt": try #require(compiled["compiledPrompt"]), "compileToken": try #require(compiled["compileToken"]),
            "shotId": shotID, "model": Self.imageModel, "aspectRatio": "16:9", "numImages": 1]

        let referenceURL = FileManager.default.temporaryDirectory.appendingPathComponent("free-\(UUID().uuidString).png")
        try Fixture.imageBytes(index: 1).write(to: referenceURL)
        defer { try? FileManager.default.removeItem(at: referenceURL) }
        let reference = MediaAsset(id: UUID().uuidString, url: referenceURL, type: .image, name: "Free reference")
        editor.mediaAssets.append(reference)

        // Several images or a mask are no production frame, whatever the model offers.
        for change in [["numImages": 2], ["maskMediaRef": reference.id]] as [[String: Any]] {
            let refused = await batch(frame.merging(change) { $1 }, purpose: "Frame", in: context)
            #expect(refused.isError)
            #expect(ToolHarness.textOf(refused).contains("one image without a mask"))
        }

        // A free image compiles its references and always asks, although the phase is approved.
        func free(compiling references: [String], sending sent: String? = nil) async throws -> [String: Any] {
            let value = try await object("compile_prompt", ["intent": "A plain color test card", "shotId": "none",
                "model": Self.imageModel, "referenceMediaRefs": references], in: context)
            return ["prompt": try #require(value["compiledPrompt"]), "compileToken": try #require(value["compileToken"]),
                "shotId": "none", "model": Self.imageModel, "expected": "A plain color test card.",
                "referenceMediaRefs": [sent ?? reference.id], "aspectRatio": "16:9", "numImages": 1]
        }
        let unbound = await batch(try await free(compiling: []), purpose: "Test card", in: context)
        #expect(unbound.isError)
        #expect(ToolHarness.textOf(unbound).contains("differ from the ones its prompt was compiled with"))
        let freeRequest = try await free(compiling: [reference.id])
        let asked = await batch(freeRequest, purpose: "Test card", in: context)
        #expect(!asked.isError, "\(ToolHarness.textOf(asked))")
        #expect(editor.generationBatchCoordinator.autoApprovingPhase == nil)
        #expect(editor.generationBatchCoordinator.pending != nil)
        editor.generationBatchCoordinator.decline(editor: editor)
        let single = await context.executor.execute(name: "generate_image", args: freeRequest)
        #expect(single.turnDisposition == .suspendTurn, "\(ToolHarness.textOf(single))")
        #expect(service.pendingSpendApproval?.requiresConfirmation == true)
        #expect(service.autoApprovingSpendPhase == nil)
        #expect(!ToolHarness.textOf(single).contains("readingTasks"))
        service.declineSpend()
        // A raw prompt has no compile answer, so its open checks come with the request.
        var rawRequest = freeRequest
        rawRequest["compileToken"] = nil
        rawRequest["rawPrompt"] = true
        rawRequest["prompt"] = "A plain color test card"
        let raw = await context.executor.execute(name: "generate_image", args: rawRequest)
        #expect(raw.turnDisposition == .suspendTurn, "\(ToolHarness.textOf(raw))")
        guard case .text(let checks)? = raw.content.last else { Issue.record("The raw request has no open checks."); return }
        let open = try #require(try JSONSerialization.jsonObject(with: Data(checks.utf8)) as? [String: Any])
        #expect((open["readingTasks"] as? [String])?.isEmpty == false)
        service.declineSpend()
        #expect(submissions == 0)

        let frameBytes = try OwnerFlowData.distinctImage(from: Fixture.imageBytes(index: 0))
        let upscaledBytes = try OwnerFlowData.distinctImage(from: Fixture.imageBytes(index: 1))
        // The production frame runs under the same approval without a card.
        let plan = try await PipelineProductionPromptCompiler.framePlan(shotID: shotID, modelID: Self.imageModel, dataRoot: root,
            catalog: .shared, frameRole: role)
        try MusicvideoGenerationHTTP.installFrameImage(endpoint: Self.imageModel, output: frameBytes,
            referenceCount: plan.bindings.count)
        var known = try Set(GenerationBatchStore.all(home: home).map(\.batch.id))
        let started = await batch(frame, purpose: "Frame", in: context)
        #expect(!started.isError, "\(ToolHarness.textOf(started))")
        #expect(editor.generationBatchCoordinator.autoApprovingPhase == "frames")
        let frameID = try await finishedOutput(editor, known: known)
        #expect(submissions == 1)
        try await Fixture.run("record_render", args: ["phase": "frames", "shot_id": shotID, "role": role, "output": frameID],
            in: context)

        // Its upscale is bound to the recorded candidate; a library image is not one.
        #expect(PipelineProductionFrameUpscale.source(reference, editor: editor) == nil)
        let asset = try #require(editor.mediaAssets.first { $0.id == frameID })
        let source = try #require(PipelineProductionFrameUpscale.source(asset, editor: editor))
        #expect(source.shotID == shotID && source.role == role)
        let entry = try #require(FalModelRegistry.entries.first { $0.id == Self.upscaler })
        guard case .upscale(let caps) = entry.uiCapabilities else { Issue.record("Expected an upscaler"); return }
        let binding = try #require(ProviderManifest.bindings(forModelId: Self.upscaler).first { $0.provider == .fal })
        let target = ResolvedGenerationTarget(modelId: Self.upscaler, provider: .fal, endpoint: Self.upscaler, binding: binding)
        func upscale(_ source: FrameUpscaleSourceV1) async throws -> (GenerationController.PreparedGeneration, GenerationPackageV1) {
            let request = try EditSubmitter.upscaleRequest(asset: asset, model: UpscaleModelConfig(entry: entry, caps: caps),
                origin: .agentTool, target: target, frameSource: source)
            let prepared = try await GenerationController.prepare(request, editor: editor).get()
            return (prepared, try await GenerationController.prepareReviewPackage(prepared, editor: editor,
                quoteLoader: { _, _ in GenerationPackageFixture.money() }))
        }
        let foreign = FrameUpscaleSourceV1(candidate: .init(id: source.candidate.id, role: source.candidate.role, path: source.candidate.path,
            sha256: String(repeating: "0", count: 64)), shotID: shotID, role: role, projectionSHA256: source.projectionSHA256)
        await #expect(throws: (any Error).self) {
            try await upscale(foreign).1.requireCurrentContext(editor: editor)
        }
        let (prepared, package) = try await upscale(source)
        try await GenerationPackageInputs.persist(package: package, snapshot: #require(prepared.references), editor: editor)
        try MusicvideoGenerationHTTP.installUpscale(endpoint: Self.upscaler, output: upscaledBytes)
        known = try Set(GenerationBatchStore.all(home: home).map(\.batch.id))
        let item = GenerationBatch.Item(id: UUID().uuidString, purpose: "Upscale the frame", package: package)
        let upscaleBatch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: package.payload.binding.projectKey,
            phase: "frames", items: [item]))
        _ = try service.presentGenerationBatch(upscaleBatch, recoveries: [item.id: GenerationBatchRecovery(options: []) { _, _ in package }],
            origin: .direct, editor: editor)
        let upscaledID = try await finishedOutput(editor, known: known)
        try await Fixture.run("record_render", args: ["phase": "frames", "shot_id": shotID, "role": role, "output": upscaledID],
            in: context)
        let snapshot = try #require(try await PipelineProductionFrameCandidates.capture(home: home).first {
            $0.shotID == shotID && $0.role == role
        })
        #expect(snapshot.items.count == 2 && snapshot.items.allSatisfy { $0.unavailable == nil })
        let upscaled = try #require(snapshot.items.first { $0.candidate.receipt.generation.assetID == upscaledID }).candidate
        let original = try #require(snapshot.items.first { $0.candidate.receipt.generation.assetID == frameID }).candidate
        #expect(upscaled.receipt.upscaleSource == source.candidate)
        #expect(upscaled.usage.plan == original.usage.plan)
        #expect(upscaled.usage.outputSHA256 == FileDigest.sha256(of: upscaledBytes))
        try expectUpscaleHistory(original: original)

        // An image nobody looked at steers no order in Frames either; a frame gets its look by its audit, any other image by a verdict.
        for id in [frameID, upscaledID] {
            let refused = await context.executor.execute(name: "compile_prompt", args: ["intent": "A plain color test card", "shotId": "none",
                "model": Self.imageModel, "referenceMediaRefs": [id]])
            // A tool result carries every media ID in its short form.
            let reason = context.executor.shorteningIds(in: .ok("(media \(id)) has no recorded visual check"), editor: editor)
            #expect(refused.isError && ToolHarness.textOf(refused).contains(ToolHarness.textOf(reason)), "\(ToolHarness.textOf(refused))")
        }
        func verdict(_ id: String) async throws -> ToolResult {
            let seen = try await object("inspect_media", ["mediaRef": id], in: context)
            let receipt = try #require(seen["observationReceipt"] as? String)
            return await context.executor.execute(name: "record_image_verdict", args: ["verdicts": [ImageVerdictFixture.arguments(
                media: id, receipt: receipt, subject: .init(kind: .image, entityID: id, name: id))]])
        }
        let ofFrame = try await verdict(frameID)
        #expect(ofFrame.isError && ToolHarness.textOf(ofFrame).contains("save_frame_audit"))
        // A look that already rejected the image is not replaced by a milder one.
        let unjudged = try ImageVerdictDocument.load(dataRoot: root)
        var rejecting = unjudged
        try rejecting.record(ImageVerdictFixture.verdict(media: upscaledID, sha256: FileDigest.sha256(of: upscaledBytes),
            subject: .init(kind: .look, entityID: "Dawn", name: "Dawn"), mismatch: "The haze is missing."))
        try rejecting.save(dataRoot: root)
        let ofRejected = try await verdict(upscaledID)
        #expect(ofRejected.isError && ToolHarness.textOf(ofRejected).contains("does not match: The haze is missing."))
        try unjudged.save(dataRoot: root)
        try saveFrameAudit(FrameAudit(shotId: shotID, role: role, renderPath: original.receipt.frame.path, renderSha256: FileDigest.sha256(of: frameBytes),
            generated: currentTimestamp(), auditor: "test", overall: .clean), dataRoot: root)
        try await ImageVerdictFixture.recordMatches([(upscaledID, .init(kind: .image, entityID: upscaledID, name: upscaledID))], in: context)
        _ = try await free(compiling: [frameID, upscaledID])

        // A generated reference rejected after its order was prepared is not sent, although the user approved the order.
        let sent = submissions
        let order = await batch(try await free(compiling: [frameID], sending: frameID), purpose: "Test card", in: context)
        #expect(!order.isError, "\(ToolHarness.textOf(order))")
        let coordinator = editor.generationBatchCoordinator, orderID = try #require(coordinator.pending?.id)
        var verdicts = try ImageVerdictDocument.load(dataRoot: root)
        try verdicts.record(ImageVerdictFixture.verdict(media: frameID, sha256: FileDigest.sha256(of: frameBytes),
            subject: .init(kind: .look, entityID: "Dusk", name: "Dusk"), mismatch: "The light is wrong."))
        try verdicts.save(dataRoot: root)
        #expect(await coordinator.approve(editor: editor, expectedBatchID: orderID, approval: .acceptUnknownPrices))
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(60))
        while coordinator.pausedBatches[orderID] == nil, coordinator.activeBatchID != nil, clock.now < deadline {
            try await clock.sleep(for: .milliseconds(50))
        }
        #expect(coordinator.pausedBatches[orderID]?.detail.contains("does not match: The light is wrong.") == true)
        #expect(submissions == sent)
    }
}
