import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Final production tool preserves the approved shot compilation", .serialized)
struct ProductionFinalPromptCompilationTests {
    @Test func nextFinalShotReturnsTheExactApprovedPromptAndBinding() async throws {
        let original = try await ProductionPlanningAcceptanceFixture.makePromotion(withLookObligation: true, presentation: .editorSession,
            finalResolution: .res720p)
        defer { original.document.close() }
        #expect(original.document.windowControllers.isEmpty)
        let catalog = ModelCatalog()
        catalog.load(entries: ModelCatalog.launchEntries)
        let activation = ProviderActivation(active: [.init(provider: .fal, transport: .api)])
        let modelID = "bytedance/seedance-2.5/reference-to-video"
        let candidates = catalog.productionRouteCandidates(activation: activation).filter { $0.modelID == modelID }
        let candidate = try #require(candidates.first)
        let mode = try #require(candidate.candidate.inputSlots.first {
            $0.id == CoreReferenceInputSlotIDV1.referenceImage
        }?.modeIDs.first)
        let editor = original.editor, root = original.dataRoot
        editor.generationBatchCoordinator.modelCatalog = catalog
        editor.generationBatchCoordinator.providerActivation = { activation }
        let executor = ToolExecutor(editor: editor, providerActivation: { activation }, modelCatalog: catalog,
            productionRouteCandidates: { _ in candidates }, catalogReadiness: { true },
            modelAvailability: ModelAvailabilityGate(), isModelEnabled: { _ in true })
        let context = ProductionPlanningAcceptanceFixture.Context(document: original.document,
            packageURL: original.packageURL, dataRoot: root, executor: executor, presentation: .editorSession)
        let inputs = try await Task.detached { try PipelineProductionPlanWriter.nativeInputs(dataRoot: root) }.value
        let second = inputs.projection.timebase.ticksPerSecond
        #expect(inputs.projection.timings.allSatisfy { $0.durationTicks == 4 * second })
        func proposed(seconds: Int64?, aspectRatio: String? = nil) throws -> [PipelineProductionPlanWriter.ShotProposal] { try inputs.proposal.shots.map { input -> PipelineProductionPlanWriter.ShotProposal in
            let old = input.execution
            let reference = try #require(input.referenceDemands.first)
            let demand = ReferenceDemandV1(id: reference.id, assetID: reference.assetID, modality: .image,
                semanticJobID: CoreReferenceSemanticJobIDV1.styleReference, isRequired: true, priority: 0,
                inputSlotID: CoreReferenceInputSlotIDV1.referenceImage, modeID: mode)
            let shot = ExecutionShotV1(id: old.id, sourceMode: .generated,
                startState: old.startState, endState: old.endState, primaryAction: old.primaryAction,
                camera: old.camera, renderability: .green, acceptance: old.acceptance,
                generationRequirement: .init(modalityID: "video", modeIDs: [mode], visibleEntityCount: 0,
                    referenceDemandIDs: [demand.id], duration: seconds.map { RequestedDurationV1(preferredSeconds: Double($0)) },
                    resolution: "720p", aspectRatio: aspectRatio))
            return .init(execution: shot, nativeDurationTicks: seconds.map { $0 * second }, sourceInTicks: 0, sourceInputRange: nil,
                coreInputs: .init(), referenceDemands: [demand], selectedModelID: modelID,
                selectedOffering: candidate.candidate.capabilities.offering)
        } }
        func arguments(_ shots: [PipelineProductionPlanWriter.ShotProposal]) throws -> [String: Any] {
            ["origin": "agentRevision", "proposal": try ProductionPlanningAcceptanceFixture.object(PipelineProductionPlanWriter.Proposal(
                expectedDraftFingerprint: inputs.proposal.expectedDraftFingerprint,
                expectedAssetGraphFingerprint: inputs.proposal.expectedAssetGraphFingerprint, shots: shots,
                sceneContinuity: inputs.proposal.sceneContinuity))]
        }
        let withoutExtraFootage = await executor.execute(name: "write_shotlist", args: try arguments(proposed(seconds: 4)))
        #expect(withoutExtraFootage.isError)
        #expect(ToolHarness.textOf(withoutExtraFootage).contains("order 6 s (nativeDurationTicks \(6 * second))"))
        #expect(try ProductionPlanningLineageV2.projection(dataRoot: root).header.revision == inputs.projection.header.revision)

        let square = await executor.execute(name: "write_shotlist", args: try arguments(proposed(seconds: nil, aspectRatio: "1:1")))
        #expect(square.isError)
        #expect(ToolHarness.textOf(square).contains("The shot orders 1:1; the Brief asks for 16:9."))
        #expect(try ProductionPlanningLineageV2.projection(dataRoot: root).header.revision == inputs.projection.header.revision)

        let shots = try proposed(seconds: nil)
        let written = try await ProductionPlanningAcceptanceFixture.run("write_shotlist", args: arguments(shots), in: context)
        #expect(written.contains("ordered_lengths"))
        // A model below the Brief's resolution is refused for a new choice and kept for a shot that already has it.
        let choices = candidates.map(PipelineProductionPlanWriter.CandidateInput.init)
        let plan = PipelineProductionPlanWriter.Proposal(expectedDraftFingerprint: inputs.proposal.expectedDraftFingerprint,
            expectedAssetGraphFingerprint: inputs.proposal.expectedAssetGraphFingerprint, shots: shots,
            sceneContinuity: inputs.proposal.sceneContinuity)
        #expect { try BriefResolutionBinding.requireRoutes(in: plan, candidates: choices, brief: .res1080p, inPlace: { inputs.proposal }) }
            throws: { $0.localizedDescription.contains("Shot 1: the selected video model delivers up to 720p, but the Brief asks for 1080p.") }
        try BriefResolutionBinding.requireRoutes(in: plan, candidates: choices, brief: .res1080p, inPlace: { plan })
        try BriefResolutionBinding.requireRoutes(in: plan, candidates: choices, brief: .res720p, inPlace: { nil })
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: root)
        for (timing, shot) in zip(projection.timings, projection.shots) {
            #expect(timing.durationTicks == 4 * second)
            #expect(timing.nativeDurationTicks == 6 * second)
            #expect(timing.sourceInTicks == second)
            #expect(shot.generationRequirement?.duration?.preferredSeconds == 6)
            #expect(shot.generationRequirement?.aspectRatio == "16:9")
            #expect(try PipelineProductionCutHandles.current(shotID: shot.id, projection: projection, dataRoot: root)
                == PipelineProductionCutHandles.Planned(pre: 1, post: 1))
        }
        // The technical editor cannot take the agreed extra footage away, on screen or when the plan is written.
        let edited = try await PipelineProductionPlanWriter.readCandidateSnapshot(shotID: try #require(shots.first).execution.id,
            editor: editor, candidateProvider: { candidates })
        #expect(PipelineProductionPlanWriter.evaluateNative(edited.currentChange, snapshot: edited).canApply)
        let agreed = edited.currentChange
        let trimmed = PipelineProductionPlanWriter.evaluateNative(.init(delivery: agreed.delivery, candidateID: agreed.candidateID,
            modeID: agreed.modeID, conditioning: agreed.conditioning, nativeDurationTicks: 4 * second, sourceInTicks: 0,
            resolution: agreed.resolution, endFrameBoundary: agreed.endFrameBoundary), snapshot: edited)
        #expect(trimmed.proposal == nil)
        #expect(trimmed.deficits == ["Shot 1 needs the extra footage set in the Brief. Generate at least 6 s and use the video from 1 s."])
        let head = try await Task.detached { try PipelineProductionPlanWriter.nativeInputs(dataRoot: root) }.value
        let bare = PipelineProductionPlanWriter.Proposal(expectedDraftFingerprint: head.proposal.expectedDraftFingerprint,
            expectedAssetGraphFingerprint: head.proposal.expectedAssetGraphFingerprint, shots: head.proposal.shots.map {
                .init(execution: $0.execution, nativeDurationTicks: 4 * second, sourceInTicks: 0, coreInputs: $0.coreInputs,
                    referenceDemands: $0.referenceDemands, selectedModelID: $0.selectedModelID, selectedOffering: $0.selectedOffering)
            }, sceneContinuity: head.proposal.sceneContinuity)
        let editAccess = try PipelineNativeEditAccess(editor: editor, label: "Extra footage")
        let editable = edited.candidates
        await #expect {
            try await Task.detached {
                try PipelineProductionPlanWriter.prepareNativePublication(proposal: bare, expectedFingerprint: head.fingerprint,
                    access: editAccess, candidates: editable).discard()
            }.value
        } throws: { $0.localizedDescription.contains("Shot 1 needs the extra footage set in the Brief.") }
        editAccess.end(editor: editor)
        #expect(try ProductionPlanningLineageV2.projection(dataRoot: root) == projection)
        // The native editor takes a plan that spells the same format differently than the chosen model.
        let current = try await PipelineProductionPlanWriter.readCandidateSnapshot(shotID: try #require(shots.first).execution.id,
            editor: editor, candidateProvider: { candidates })
        let spelled = try String(decoding: JSONEncoder().encode(current.proposal), as: UTF8.self)
        #expect(spelled.contains("\"16:9\""))
        let respelled = try JSONDecoder().decode(PipelineProductionPlanWriter.Proposal.self,
            from: Data(spelled.replacingOccurrences(of: "\"16:9\"", with: "\"1280:720\"").utf8))
        #expect(PipelineProductionPlanWriter.evaluateNative(current.currentChange, snapshot: .init(brief: current.brief,
            projection: current.projection, shot: current.shot, proposal: respelled, candidates: current.candidates,
            fingerprint: current.fingerprint, currentChange: current.currentChange, draft: current.draft, timing: current.timing,
            assets: current.assets, promotion: current.promotion, preparationFingerprint: current.preparationFingerprint)).deficits == [])
        try await ProductionPlanningAcceptanceFixture.approve("shotlist", in: context)
        try await ProductionPlanningAcceptanceFixture.prepareImportedSanity(in: context)
        try await ProductionPlanningAcceptanceFixture.approve("sanity", in: context)
        try await ProductionPlanningAcceptanceFixture.prepareEmptyFrames(in: context)
        try await ProductionPlanningAcceptanceFixture.approve("frames", in: context)
        let document = context.document, home = context.packageURL
        try await withPromptCompilerTimeLimit {
            let context = ProductionPlanningAcceptanceFixture.Context(document: document,
                packageURL: home, dataRoot: root, executor: executor, presentation: .editorSession)
            let later = try #require(shots.last).execution
            let steering = [PromptSteeringV1(axis: .camera, reason: .deliberateLook, basis: "The room is seen from one fixed point.")]
            let planned = try ProductionPlanningLineageV2.projection(dataRoot: root).shots
            let lease = try #require(editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: root, label: "Steering"))
            try RenderReviewSteering().renewed([later.id: steering], shots: planned)
                .write(access: PipelinePlanningWriteAccess(dataRoot: root, declaration: .init(packName: editor.declaredPluginName,
                    binding: editor.declaredPluginBinding, productionContract: editor.declaredProductionContract), phase: "render_review"))
            editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: root, id: lease)
            let inspected = try await ProductionPlanningAcceptanceFixture.captureReview(in: context)
            #expect(inspected.shots.map(\.steering) == planned.map { $0.id == later.id ? steering : [] })
            #expect(context.document.windowControllers.isEmpty)
            #expect(Set(inspected.references.map(\.id)).count == inspected.references.count)
            for shot in shots {
                let bundle = try PipelineProductionInputMaterializer.requireCurrent(shotID: shot.execution.id, dataRoot: root)
                let planned = bundle.receipt.plannedRoute
                #expect(planned.id == bundle.receipt.route.id && planned.path != bundle.receipt.route.path)
                #expect(inspected.shots.first { $0.shotID == shot.execution.id }?.review.route == bundle.receipt.route)
                for reference in [planned, bundle.receipt.graph, bundle.receipt.route] {
                    #expect(inspected.references.contains {
                        $0.path == reference.path && $0.sha256 == reference.sha256 && $0.role == reference.role
                    })
                }
            }
            _ = try await PipelineRenderReviewWriter.recordNativeReview(snapshot: inspected, findings: [], editor: editor)
            try await ProductionPlanningAcceptanceFixture.approve("render_review", in: context)
            let first = try #require(shots.first)
            let reviewed = try #require(inspected.shots.first { $0.shotID == first.execution.id })
            let reference = try #require(reviewed.review.compiledPrompt)
            let approved = try ProductionCompiledPromptStore.load(reference, dataRoot: root)
            let promptBytes = try Data(contentsOf: root.appendingPathComponent(reference.path))
            let reviewBytes = try Data(contentsOf: root.appendingPathComponent(RenderReviewV1.currentPath))
            #expect(approved.shotID == first.execution.id)
            #expect(approved.modality == "video")
            #expect(approved.modelID == modelID)
            #expect(!reviewed.review.conditioning.isEmpty)
            #expect(approved.text.contains("1s of near-stillness"))
            #expect(approved.text.contains("holding the final pose for 1s"))

            for _ in 0..<2 {
                let result = await executor.execute(name: "next_render_shot", args: ["phase": "final"])
                try #require(!result.isError, Comment(rawValue: ToolHarness.textOf(result)))
                let value = try #require(JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(result).utf8)) as? [String: Any])
                let text = try #require(value["compiled_prompt"] as? String)
                let token = try #require(value["compileToken"] as? String)
                #expect(value["shot_id"] as? String == first.execution.id)
                #expect(value["generation_model"] as? String == modelID)
                #expect(value["video_generation_required"] as? Bool == true)
                #expect(value["done"] as? Bool == false)
                #expect(Data(text.utf8) == Data(approved.text.utf8))
                #expect(PromptCompiler.validate(token: token, text: text, modelId: modelID, binding: approved.binding))
                let actual = try await PromptCompiler.currentBinding(editor: editor, shotId: first.execution.id,
                    modality: .video, modelId: modelID, modelCatalog: catalog)
                #expect(actual.matchesCurrentState(of: approved.binding))
                #expect(approved.binding.promptIRSHA256 == FileDigest.sha256(of: approved.sourceIR))
                #expect(approved.binding.projectionSHA256 != nil)
                #expect(try Data(contentsOf: root.appendingPathComponent(reference.path)) == promptBytes)
                #expect(try Data(contentsOf: root.appendingPathComponent(RenderReviewV1.currentPath)) == reviewBytes)
                #expect(editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil)
            }

            // render.md lets the agent order a later shot first, through compile_prompt.
            #expect(later.id != first.execution.id)
            let laterReference = try #require(inspected.shots.first { $0.shotID == later.id }?.review.compiledPrompt)
            let reviewedLater = try ProductionCompiledPromptStore.load(laterReference, dataRoot: root)
            #expect(reviewedLater.steering == steering)
            for refused in [[["axis": "camera", "reason": "canon", "basis": "Another line."]],
                            [["axis": "rescue_cut", "reason": "failed_batch", "basis": "The last batch failed."]]] {
                let result = await executor.execute(name: "compile_prompt",
                    args: ["intent": later.primaryAction, "shotId": later.id, "model": modelID, "steering": refused])
                #expect(result.isError)
                #expect(ToolHarness.textOf(result).contains("Renew the Render Review of this shot: call get_render_review_inputs"))
            }
            let direct = await executor.execute(name: "compile_prompt",
                args: ["intent": later.primaryAction, "shotId": later.id, "model": modelID])
            try #require(!direct.isError, Comment(rawValue: ToolHarness.textOf(direct)))
            let directValue = try #require(JSONSerialization.jsonObject(with: Data(ToolHarness.textOf(direct).utf8)) as? [String: Any])
            #expect(directValue["compiledPrompt"] as? String == reviewedLater.text)
            let directToken = try #require(directValue["compileToken"] as? String)
            #expect(PromptCompiler.validate(token: directToken, text: reviewedLater.text, modelId: modelID, binding: reviewedLater.binding))

            // The same text under another binding is refused before the provider is asked.
            let selection = try PipelineProductionRouting.requireCurrent(shotID: later.id, dataRoot: root,
                activation: activation, candidateProvider: { _ in candidates })
            let proof = try await executor.productionVideoInputs(selection: selection, editor: editor, dataRoot: root).routingProof
            var input = GenerationInput(prompt: reviewedLater.text, model: modelID, duration: 6, aspectRatio: "16:9", resolution: "720p")
            input.promptShotId = later.id
            input.promptProjectKey = reviewedLater.binding.projectKey
            input.promptShotFingerprint = reviewedLater.binding.shotFingerprint
            try PipelineProductionSubmissionAuthority.requireReviewed(input: input, binding: reviewedLater.binding, proof: proof,
                editor: editor, dataRoot: root)
            #expect(throws: (any Error).self) {
                try PipelineProductionSubmissionAuthority.requireReviewed(input: input,
                    binding: reviewedLater.binding.withPromptIRSHA256("none"), proof: proof, editor: editor, dataRoot: root)
            }

            do {
                _ = try await PromptCompiler.compile(intent: first.execution.primaryAction, modelId: modelID,
                    modality: .video, editor: editor, shotId: first.execution.id, modelCatalog: catalog)
                Issue.record("A shot-bound compile accepted a missing current shot projection.")
            } catch let error as ToolError {
                #expect(error.message == "Shot-bound compilation requires the current shot projection.")
            }
            #expect(try Data(contentsOf: root.appendingPathComponent(reference.path)) == promptBytes)
        }
    }
}
