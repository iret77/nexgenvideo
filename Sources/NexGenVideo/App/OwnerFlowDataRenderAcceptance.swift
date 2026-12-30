import AppKit
import AVFoundation
import Foundation
import NexGenEngine

/// The Render data of the owner flows: the generated take, its review and range, and the production cut.
extension OwnerFlowData {
    /// The in-process HTTP provider of the generated media; it never reaches the network.
    @MainActor final class Simulator {
        let route: Route
        let session: URLSession

        init(route: Route) {
            self.route = route
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [MusicvideoGenerationHTTP.self]
            configuration.timeoutIntervalForRequest = 10
            session = URLSession(configuration: configuration)
        }

        func close() { session.invalidateAndCancel(); MusicvideoGenerationHTTP.clear() }

        func configure(editor: EditorViewModel) {
            let activation = route.activation
            editor.generationService.reconciliation = ProviderRunReconciliation(session: session,
                providerKey: { $0 == .fal ? "simulator-only-key" : nil }, falCharge: { _, _, _ in nil })
            editor.generationBatchCoordinator.catalogReadiness = {}
            editor.generationBatchCoordinator.providerActivation = { activation }
            editor.generationBatchCoordinator.modelCatalog = route.catalog
            editor.generationBatchCoordinator.quoteLoader = { _, _ in
                throw GenerationBackendError.transport("The isolated acceptance provider has no live price.")
            }
        }
    }

    /// What the generated take proved; the native driver records it as evidence.
    struct GeneratedTake {
        let shotID: String
        let takeID: String
        let batchID: String
        let packageID: String
        let outputSHA256: String
        let promptSHA256: String
        let reviewFingerprint: String
        let providerRequests: Int
        let approvedNatively: Bool
        let musicArc: MusicArcSectionV1?
        typealias TimingAudio = (sha256: String, byteCount: Int, modeID: String, semanticJobID: String)
        let timingAudio: TimingAudio?
    }

    /// Generates the first planned shot through the real batch path and records its take. `approve` decides the
    /// presented batch: natively by its click, or headless by the call that click makes. It calls `ready` right before.
    static func generateTake(context: Context, simulator: Simulator, sourceVideo: URL, timingAudio: Bool,
                             origin: ToolCallOrigin,
                             approve: @MainActor (_ batchID: String, _ ready: () throws -> Void) async throws -> Void) async throws -> GeneratedTake {
        let editor = context.editor, root = context.dataRoot, route = simulator.route, modelID = route.modelID
        guard let home = editor.workingRoot, let model = route.catalog.video.first(where: { $0.id == modelID }) else {
            throw GateBlocked("The acceptance document has no provider route for its generated shot.")
        }
        // Earlier sketch and Bible generations in this project already spent and hold batch authority.
        let spendBefore = editor.generationLog.spendEvents
        let batchesBefore = try Set(GenerationBatchStore.all(home: home).map(\.batch.id))
        try await ProductionPlanningAcceptanceFixture.run("run_phase", args: ["phase": "render"], in: context)
        let projection = try await Task.detached { try ProductionPlanningLineageV2.projection(dataRoot: root) }.value
        guard let shot = projection.shots.first, shot.sourceMode == .generated else { throw GateBlocked("The first canonical shot is not generated.") }
        try await ProductionPlanningAcceptanceFixture.requireNextFinalShot(shot.id, in: context)
        let outputBytes = try await Task.detached { try Data(contentsOf: sourceVideo) }.value
        let imageDemands = projection.shots.first?.generationRequirement?.referenceDemandIDs.count ?? 0
        if timingAudio { try MusicvideoGenerationHTTP.installPerformance(endpoint: modelID, output: outputBytes, imageCount: imageDemands) }
        else { try MusicvideoGenerationHTTP.install(endpoint: modelID, output: outputBytes, imageCount: imageDemands) }
        let executor = route.executor(editor: editor)
        let selection = try PipelineProductionRouting.requireCurrent(shotID: shot.id, dataRoot: root,
            activation: route.activation, candidateProvider: { _ in route.candidates })
        let libraryBeforePreflight = editor.mediaAssets.map(\.id)
        let inputs = try await executor.productionVideoInputs(selection: selection, editor: editor, dataRoot: root)
        guard editor.mediaAssets.map(\.id) == libraryBeforePreflight else {
            throw GateBlocked("Inspecting the approved source plan imported media before generation approval.")
        }
        let compilerShot = try PromptCompiler.currentShotProjection(editor: editor, shotId: shot.id)
        let compiled = try await PromptCompiler.compile(intent: shot.primaryAction, modelId: modelID,
            modality: .video, editor: editor, shotId: shot.id,
            shot: compilerShot, modelCatalog: route.catalog)
        let inspected = try await PipelineRenderReviewWriter.capture(editor: editor)
        guard let reviewedShot = inspected.shots.first(where: { $0.shotID == shot.id }),
              reviewedShot.compiledPrompt == compiled.text, reviewedShot.modelID == modelID,
              reviewedShot.review.promptIRSHA256 == compiled.binding.promptIRSHA256 else {
            throw GateBlocked("The actual generation direction differs from the native pre-render inspection.")
        }
        var musicArc: MusicArcSectionV1?
        if editor.declaredPluginBinding?.id == "musicvideo" {
            let music = try await Task.detached {
                try MusicvideoProductionExtensionStoreV2.requireCurrent(projection: projection, dataRoot: root)
            }.value
            guard let section = music.visualArc.sections.first(where: { $0.shotIDs.contains(shot.id) }),
                  !section.visualFunction.isEmpty, !section.changeExplanation.isEmpty,
                  compiled.text.contains(section.visualFunction), compiled.text.contains(section.changeExplanation) else {
                throw GateBlocked("The actual compiled Music Video prompt omitted its approved section's visual function or change.")
            }
            musicArc = section
        }
        let request = GenerationRequest(modality: .video, modelId: modelID, intent: compiled.text,
            aspectRatio: "16:9", durationSeconds: 8, outputResolution: "720p", placement: .mediaLibrary(folderId: nil),
            origin: .agentTool, target: selection.target, precompiled: (compiled.text, compiled.token, compiled.binding),
            submission: .video(make: { [modelID] text in
                var input = GenerationInput(prompt: text, model: modelID, duration: 8, aspectRatio: "16:9", resolution: "720p")
                input.videoDuration = .seconds(8)
                input.promptShotId = compiled.binding.shotId; input.promptProjectKey = compiled.binding.projectKey
                input.promptShotFingerprint = compiled.binding.shotFingerprint; input.productionRouting = inputs.routingProof
                return VideoGenerationSubmission.make(genInput: input, model: model,
                    offeringCapabilities: inputs.offeringCapabilities, inputAssets: inputs.assets,
                    placeholderDuration: 8, name: "HTTP simulator · native V2 shot", generateAudio: false)
            }))
        let prepared = try await GenerationController.prepare(request, editor: editor).get()
        let noPrice: GenerationBudgetGuard.QuoteLoader = { _, _ in throw GenerationBackendError.transport("The HTTP simulator has no monetary quote.") }
        let package = try await GenerationController.prepareReviewPackage(prepared, editor: editor, quoteLoader: noPrice)
        guard let references = prepared.references, MusicvideoGenerationHTTP.requests.isEmpty,
              editor.generationLog.spendEvents == spendBefore else { throw GateBlocked("Preparing the candidate dispatched or spent before native approval.") }
        try await GenerationPackageInputs.persist(package: package, snapshot: references, editor: editor)
        let item = GenerationBatch.Item(id: UUID().uuidString, purpose: "Generate the first approved V2 shot", package: package)
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: package.payload.binding.projectKey, phase: "render", items: [item]))
        let coordinator = editor.generationBatchCoordinator
        coordinator.quoteLoader = noPrice
        let option = SpendOption(modelId: modelID, modelName: model.displayName, target: selection.target,
            requiresCatalogAvailability: true, generationPackage: package)
        _ = try editor.agentService.presentGenerationBatch(batch, recoveries: [item.id: GenerationBatchRecovery(options: [option]) { currentEditor, _ in
            try await GenerationController.prepareReviewPackage(prepared, editor: currentEditor, quoteLoader: noPrice)
        }], origin: origin, editor: editor)
        var awaitingApproval = false
        try await approve(batch.id) {
            awaitingApproval = try Set(GenerationBatchStore.all(home: home).map(\.batch.id)) == batchesBefore && MusicvideoGenerationHTTP.requests.isEmpty
                && editor.generationLog.spendEvents == spendBefore && coordinator.pending?.id == batch.id && coordinator.startsApprovedBatches
            guard awaitingApproval else { throw GateBlocked("Native batch authority or spend existed before the decision.") }
        }
        guard awaitingApproval else { throw GateBlocked("The generated take was approved without its pre-decision check.") }
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(60))
        while true {
            if let value = try? GenerationBatchStore.load(id: batch.id, home: home), let state = value.journal.executions.first?.state,
               [.complete, .blocked, .failed, .canceled].contains(state), coordinator.activeBatchID == nil, !editor.agentService.isStreaming { break }
            guard clock.now < deadline else { throw GateBlocked("The approved HTTP output did not complete within 60 seconds.") }
            try await clock.sleep(for: .milliseconds(50))
        }
        let stored = try GenerationBatchStore.load(id: batch.id, home: home)
        let approvedNatively = stored.authorityAvailable && stored.journal.executions.first?.state == .complete
        guard stored.journal.executions.first?.state == .complete, let assetID = stored.journal.executions.first?.outputAssetIDs.first,
              let asset = editor.mediaAssets.first(where: { $0.id == assetID }), asset.pendingDownloadURL == nil,
              asset.generationInput?.generationPackageID == package.id, let transaction = asset.generationInput?.spendTransactionId,
              stored.authorityAvailable, stored.batch.payload.items.first?.package == package,
              stored.journal.pricingOverrideItemIDs == [item.id], try FileDigest.sha256(of: asset.url) == FileDigest.sha256(of: outputBytes) else {
            throw GateBlocked(stored.journal.executions.first?.detail ?? "The real provider path lost its immutable output package.")
        }
        let events = editor.generationLog.spendEvents.filter { $0.transactionId == transaction }
        let images = selection.referencePlan.bindings.filter { $0.modality == .image }
        let uploaded = MusicvideoGenerationHTTP.uploadedReferences
        let expectedImages = try images.map { try Data(contentsOf: ProjectLocalFile.requireHash($0.sha256, at: $0.path, dataRoot: root)) }
        guard events.map(\.kind) == [.reserved, .submitted, .settled], events.allSatisfy({ $0.money == nil }),
              events.first(where: { $0.kind == .submitted })?.providerRequestId == MusicvideoGenerationHTTP.requestID,
              MusicvideoGenerationHTTP.submittedPrompt == compiled.text,
              MusicvideoGenerationHTTP.submittedEnvelopeMatches(duration: 8, timingAudio: timingAudio, imageCount: images.count),
              MusicvideoGenerationHTTP.unexpectedRequests.isEmpty, !images.isEmpty, images.count == imageDemands,
              selection.referencePlan.bindings.count == images.count + (timingAudio ? 1 : 0),
              Set(expectedImages).count == expectedImages.count,
              uploaded.count == expectedImages.count, Set(uploaded) == Set(expectedImages) else {
            throw GateBlocked("The HTTP path differs from its approved prompt, reference bytes, duration or spend evidence.")
        }
        var timing: GeneratedTake.TimingAudio?
        if timingAudio {
            guard let audio = selection.referencePlan.bindings.first(where: { $0.modality == .audio }),
                  ProductionIdentifierNormalizerV1.matches(audio.semanticJobID, CoreReferenceSemanticJobIDV1.audioTiming),
                  let bytes = MusicvideoGenerationHTTP.uploadedTimingAudio,
                  bytes == (try Data(contentsOf: ProjectLocalFile.requireHash(audio.sha256, at: audio.path, dataRoot: root))) else {
                throw GateBlocked("The actual provider upload did not contain the exact host-exported phrase audio.")
            }
            timing = (audio.sha256, bytes.count, audio.modeID, audio.semanticJobID)
        }
        let recorded = await executor.execute(name: "record_render", args: ["phase": "final", "shot_id": shot.id, "output": assetID])
        guard !recorded.isError, recorded.turnDisposition == .continueTurn else {
            let detail = recorded.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
            throw GateBlocked("The V2 writer rejected actual generated output: " + detail)
        }
        let takeID = PipelineRenderTakeStore.identity(eventID: assetID, outputSHA256: FileDigest.sha256(of: outputBytes))
        let take = try await TakeReview.capture(takeID: takeID, home: home, editor: editor)
        guard abs(take.durationSeconds - 8) <= 1 / Double(editor.timeline.fps), take.take.output.sha256 == FileDigest.sha256(of: outputBytes) else {
            throw GateBlocked("The recorded take differs from the submitted complete provider duration and bytes.")
        }
        return GeneratedTake(shotID: shot.id, takeID: takeID, batchID: batch.id, packageID: package.id, outputSHA256: take.take.output.sha256,
            promptSHA256: FileDigest.sha256(of: Data(compiled.text.utf8)), reviewFingerprint: inspected.fingerprint,
            providerRequests: MusicvideoGenerationHTTP.requests.count, approvedNatively: approvedNatively,
            musicArc: musicArc, timingAudio: timing)
    }

    /// The headless decision: the call the batch card's approve button makes.
    /// The card checks the inputs when it appears; that check replaces the one inside an approval in progress, which then ends
    /// undecided and without a reason. The button is disabled meanwhile, so the decision is made again once the check is over.
    static func approveBatch(_ editor: EditorViewModel) -> @MainActor (String, () throws -> Void) async throws -> Void {
        { batchID, ready in
            let coordinator = editor.generationBatchCoordinator
            let clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(30))
            @MainActor func requireRepeatable() throws {
                if let reason = coordinator.error ?? coordinator.preflightIssue { throw GateBlocked(reason) }
                guard clock.now < deadline else { throw GateBlocked("The generation batch approval was refused without a reason for 30 seconds.") }
            }
            while true {
                try ready()
                guard let pending = coordinator.pending, pending.id == batchID else { throw GateBlocked("The generation batch is no longer pending.") }
                if await coordinator.approve(editor: editor, expectedBatchID: batchID,
                    approval: pending.totalEUR == nil ? .acceptUnknownPrices : .verifiedPrices) { return }
                try requireRepeatable()
                try await clock.sleep(for: .milliseconds(50))
                try requireRepeatable()
            }
        }
    }

    // MARK: - Take review

    /// The six passes of a reviewed take over `seconds`; identity conforms, the others accept the synthetic composition.
    static func takeFindings(seconds: Double) -> [TakeReview.Finding] {
        TakeReview.Pass.allCases.map { pass in
            .init(pass: pass, verdict: pass == .identity ? .conforms : .acceptedDeviation,
                observation: "Native acceptance \(pass.rawValue): the moving synthetic source is an intentional test composition.",
                startSeconds: 0, endSeconds: seconds)
        }
    }

    /// Every required result seen over the whole take; nil where the project's knowledge requires none.
    static func takeRequirements(_ snapshot: TakeReview.Snapshot) -> [TakeReview.RequirementResult]? {
        snapshot.requirements?.map { requirement in
            .init(requirement: requirement, verdict: .seen,
                observation: "Native acceptance: the synthetic composition holds in every played frame.",
                startSeconds: 0, endSeconds: snapshot.durationSeconds, holdsThroughout: requirement.kind == .acceptance)
        }
    }

    /// The six conforming passes of a reviewed source range.
    static func rangeFindings(firstFrame: Int, endFrame: Int, fps: Int) -> [TakeReview.Finding] {
        TakeReview.Pass.allCases.map { pass in
            .init(pass: pass, verdict: .conforms,
                observation: "Native range \(pass.rawValue): inspected the complete chosen source frames \(firstFrame)–\(endFrame).",
                startSeconds: 0, endSeconds: Double(endFrame - firstFrame) / Double(fps))
        }
    }

    /// The planned range of a take with one second of handle before it.
    static func plannedRange(takeID: String, context: Context) async throws -> ReviewedTakeRange.Range {
        let editor = context.editor, root = context.dataRoot
        guard let home = editor.workingRoot else { throw GateBlocked("The take project closed.") }
        let snapshot = try await TakeReview.capture(takeID: takeID, home: home, editor: editor)
        let projection = try await Task.detached { try ProductionPlanningLineageV2.projection(dataRoot: root) }.value
        guard let timing = projection.timing(for: snapshot.take.shotID), editor.timeline.fps > 0 else {
            throw GateBlocked("The selected take has no canonical planned duration.")
        }
        let count = projection.timebase.seconds(for: timing.durationTicks) * Double(editor.timeline.fps)
        guard count.isFinite, count > 0, abs(count - count.rounded()) < 0.000001, count < Double(Int.max / 2) else {
            throw GateBlocked("The planned take range is not an exact timeline frame count.")
        }
        let first = editor.timeline.fps, end = first + Int(count.rounded())
        guard Double(end) / Double(editor.timeline.fps) < snapshot.durationSeconds else {
            throw GateBlocked("The generated candidate needs real leading and trailing media outside the selected range.")
        }
        return .init(startFrame: first, endFrame: end, fps: editor.timeline.fps)
    }

    /// Take Review: the six passes saved, the whole take selected, then its planned range reviewed and used for the shot.
    @discardableResult
    static func reviewTake(_ takeID: String, context: Context) async throws -> String {
        let editor = context.editor
        guard let home = editor.workingRoot else { throw GateBlocked("The take project closed.") }
        let snapshot = try await TakeReview.capture(takeID: takeID, home: home, editor: editor)
        try await TakeReview.save(snapshot: snapshot, requirements: takeRequirements(snapshot),
            findings: takeFindings(seconds: snapshot.durationSeconds), editor: editor)
        await editor.refreshEngineState()
        try await TakeReview.select(take: snapshot.take, home: snapshot.home, editor: editor)
        let range = try await plannedRange(takeID: takeID, context: context)
        let reviewID = try await ReviewedTakeRange.save(snapshot: snapshot, range: range,
            findings: rangeFindings(firstFrame: range.startFrame, endFrame: range.endFrame, fps: range.fps), editor: editor)
        try await PipelineProductionRenderWriter.selectRangeNative(reviewID: reviewID, editor: editor)
        await editor.refreshEngineState()
        let root = context.dataRoot, shotID = snapshot.take.shotID
        let selected = try await Task.detached { try PipelineProductionRenderWriter.requireSelected(shotID: shotID, dataRoot: root) }.value
        guard selected.selection.takeID == takeID, selected.selection.nativeRange?.id == reviewID else {
            throw GateBlocked("The reviewed take and range are not the shot's selection.")
        }
        return reviewID
    }

    // MARK: - Performance alignment

    static func alignmentObservation(_ binding: PipelineProductionPerformanceAlignment.Binding) -> String {
        "Played the complete image range with the original song from \(binding.songStart.value)/\(binding.songStart.timescale) for \(binding.duration.value)/\(binding.duration.timescale); the moving test shape preserves this timing."
    }

    /// Confirms every shot of the timing phrase, as its alignment sheet does after a complete preview.
    static func alignPerformance(in context: Context) async throws {
        let root = context.dataRoot
        let projection = try await Task.detached { try ProductionPlanningLineageV2.projection(dataRoot: root) }.value
        for shot in projection.shots {
            guard let snapshot = try await PipelineProductionPerformanceAlignment.capture(shotID: shot.id, editor: context.editor) else {
                throw GateBlocked("Shot \(shot.id) has no timing phrase to align.")
            }
            defer { PipelineProductionPerformanceAlignment.discard(snapshot) }
            _ = try await PipelineProductionPerformanceAlignment.record(snapshot: snapshot, watchedAndListened: true,
                observation: alignmentObservation(snapshot.binding), editor: context.editor)
        }
        await context.editor.refreshEngineState()
    }

    // MARK: - Production cut

    /// The production cut the Render surface builds once every shot has its selection.
    static func assemble(in context: Context) async throws {
        let text = try await ProductionPlanningAcceptanceFixture.run("next_render_shot", args: ["phase": "final"], in: context)
        guard let next = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], next["done"] as? Bool == true else {
            throw GateBlocked("A shot still has no selected take before the production cut: \(text)")
        }
        let snapshot = try await PipelineProductionAssemblyController.capture(editor: context.editor)
        guard snapshot.state == .ready else { throw GateBlocked("The production cut is not ready: \(snapshot.message)") }
        try await PipelineProductionAssemblyController.build(expected: snapshot, rebuild: false, editor: context.editor)
        let built = try await PipelineProductionAssemblyController.capture(editor: context.editor)
        guard built.state == .assembled else { throw GateBlocked("The production cut did not assemble: \(built.message)") }
        await context.editor.refreshEngineState()
    }

    /// The Render take: the generated take through its batch, review and range.
    static func take(state: inout State, context: Context) async throws {
        if state.variant.generatesFirstShot {
            guard let simulator = state.simulator else { throw GateBlocked("The generated take needs the isolated HTTP provider.") }
            let take = try await generateTake(context: context, simulator: simulator, sourceVideo: state.sourceVideo,
                timingAudio: state.variant.timingAudio, origin: .direct, approve: approveBatch(context.editor))
            state.takeID = take.takeID
            state.timingAudio = take.timingAudio
            state.rangeID = try await reviewTake(take.takeID, context: context)
        }
    }
}
