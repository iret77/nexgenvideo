import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Production references and routes in the agent's tools", .serialized)
struct ProductionReferenceRoleTests {
    private typealias Planning = ProductionPlanningAcceptanceFixture
    private static let modelID = "bytedance/seedance-2.5/reference-to-video"

    @MainActor
    private final class Providers {
        var catalog = ModelCatalog()
        var activation = ProviderActivation(active: [.init(provider: .fal, transport: .api)])
        var priced: [GenerationPricingInput] = []

        init() { catalog.load(entries: ModelCatalog.launchEntries) }
    }

    /// A project past its Bible with a character, a place, an object, a motion clip and a voice, in that order.
    @MainActor
    private struct Fixture {
        let context: ProductionPlanningAcceptanceFixture.Context
        let providers: Providers
        let assets: [AssetGraphNodeV1]

        func refusal(_ tool: String, _ args: [String: Any]) async -> String {
            let result = await context.executor.execute(name: tool, args: args)
            return result.isError ? ToolHarness.textOf(result) : "accepted"
        }
    }

    @Test func eachReferenceKeepsItsRoleAndAStoppedRouteNamesItsCause() async throws {
        let project = try await makeProject()
        let context = project.context
        defer { context.document.close() }
        try await Planning.run("write_shotlist", args: arguments(project, modelID: Self.modelID), in: context)
        try await approveUpToRender(in: context)

        let next = try await Planning.run("next_render_shot", args: ["phase": "final"], in: context)
        let shot = try #require(JSONSerialization.jsonObject(with: Data(next.utf8)) as? [String: Any])
        let prompt = try #require(shot["compiled_prompt"] as? String)
        for line in ["<hero / front> identity, wardrobe state, and visible design", "<plaza / wide> layout, materials, and spatial continuity",
                     "<lantern / closed> appearance, scale, and ownership", "defines motion and pacing only", "voice timbre and delivery only"] {
            #expect(prompt.components(separatedBy: line).count == 2, "\(line) in: \(prompt)")
        }
        #expect(!prompt.contains("performs the approved job"))

        var request: [String: Any] = ["prompt": prompt, "compileToken": try #require(shot["compileToken"] as? String),
            "shotId": try #require(shot["shot_id"] as? String), "model": Self.modelID]
        let planned = await project.refusal("generate_video", request)
        #expect(!planned.localizedCaseInsensitiveContains("media reference"), "\(planned)")
        request["referenceImageMediaRefs"] = ["another-image"]
        let substituted = await project.refusal("generate_video", request)
        #expect(substituted.contains("The media references of a planned shot come from its reviewed plan."), "\(substituted)")

        let live = project.providers.activation
        project.providers.activation = ProviderActivation(active: [])
        let switchedOff = await project.refusal("next_render_shot", ["phase": "final"])
        #expect(switchedOff.contains("fal.ai is switched off"))
        project.providers.activation = live
        load(ModelCatalog.launchEntries.filter { $0.id != Self.modelID }, into: project)
        let unavailable = await project.refusal("next_render_shot", ["phase": "final"])
        #expect(unavailable.contains("\(Self.modelID) is not available at fal.ai"))
        load(ModelCatalog.launchEntries.map { entry in
            guard entry.id == Self.modelID else { return entry }
            var changed = entry
            changed.offers = entry.offers?.map { offer in
                var offer = offer
                offer.productionQualityTargetIDs = ["changed-after-planning"]
                return offer
            }
            return changed
        }, into: project)
        let changed = await project.refusal("next_render_shot", ["phase": "final"])
        #expect(changed.contains("The capabilities of \(Self.modelID) changed after it was chosen"))
    }

    /// The first resolution of this model is 480p; the Brief asks for 720p.
    @Test func aPlannedVideoIsSubmittedAndPricedAtTheResolutionOfTheBrief() async throws {
        if !ModelCatalog.shared.video.contains(where: { $0.id == Self.modelID }) { ModelCatalog.shared.load(entries: ModelCatalog.launchEntries) }
        let project = try await makeProject()
        let context = project.context, editor = context.editor, root = context.dataRoot
        defer { context.document.close() }
        let candidates = project.providers.catalog.productionRouteCandidates(activation: project.providers.activation)
        #expect(candidates.first(where: { $0.modelID == Self.modelID })?.target?.binding?.resolvedVideoCapabilities?.resolutions?.first == "480p")
        let lower = await project.refusal("write_shotlist", try arguments(project, modelID: Self.modelID, resolution: "480p"))
        #expect(lower.contains("The shot orders 480p; the Brief asks for 720p."), "\(lower)")
        try await Planning.run("write_shotlist", args: arguments(project, modelID: Self.modelID, resolution: nil), in: context)
        let written = try ProductionPlanningLineageV2.projection(dataRoot: root)
        #expect(written.shots.allSatisfy { $0.generationRequirement?.resolution == "720p" })

        // An older plan names no resolution. Writing it again keeps it, so its takes stay valid.
        let shotID = try #require(written.shots.first?.id)
        func settle(_ resolution: String?) async throws -> ProductionPlanProjectionV1 {
            let snapshot = try await PipelineProductionPlanWriter.readCandidateSnapshot(shotID: shotID, editor: editor, candidateProvider: { candidates })
            let current = snapshot.currentChange
            return try await PipelineProductionPlanWriter.applyNative(.init(delivery: current.delivery, candidateID: current.candidateID,
                modeID: current.modeID, conditioning: current.conditioning, nativeDurationTicks: current.nativeDurationTicks,
                sourceInTicks: current.sourceInTicks, resolution: resolution, endFrameBoundary: current.endFrameBoundary),
                snapshot: snapshot, editor: editor, candidateProvider: { candidates })
        }
        // The user may choose another resolution in the technical settings.
        #expect(try await settle("480p").shots.first?.generationRequirement?.resolution == "480p")
        let open = try #require(try await settle(nil).shots.first?.generationRequirement)
        #expect(open.resolution == nil)
        let placed = try await Task.detached { try PipelineProductionPlanWriter.nativeInputs(dataRoot: root).proposal }.value
        let inputs = candidates.map(PipelineProductionPlanWriter.CandidateInput.init)
        #expect(try PipelineProductionPlanWriter.orderingBriefResolution(placed, candidates: inputs, brief: .res720p, kept: placed.shots) == placed)
        #expect(try PipelineProductionPlanWriter.orderingBriefResolution(placed, candidates: inputs, brief: .res720p, kept: [])
            .shots.first?.execution.generationRequirement?.resolution == "720p")

        try await approveUpToRender(in: context)
        let next = try await Planning.run("next_render_shot", args: ["phase": "final"], in: context)
        let shot = try #require(JSONSerialization.jsonObject(with: Data(next.utf8)) as? [String: Any])
        #expect(shot["shot_id"] as? String == shotID)
        let request: [String: Any] = ["prompt": try #require(shot["compiled_prompt"] as? String),
            "compileToken": try #require(shot["compileToken"] as? String), "shotId": shotID, "model": Self.modelID]
        let refused = await project.refusal("generate_video", request.merging(["resolution": "480p"]) { $1 })
        #expect(refused.contains("The shot orders 480p; the Brief asks for 720p."), "\(refused)")

        let collector = GenerationBatchPreparation()
        let prepared = await GenerationBatchPreparation.$current.withValue(collector) {
            await context.executor.execute(name: "generate_video", args: request)
        }
        try #require(!prepared.isError, Comment(rawValue: ToolHarness.textOf(prepared)))
        let package = try #require(collector.entries.first?.package)
        let submitted = package.payload.generationInput
        #expect(submitted.resolution == "720p")
        #expect(try package.pricingInput().resolution == "720p")
        #expect(project.providers.priced.map { $0.resolution } == ["720p"])

        // A take ordered lower before can be repaired at the resolution of the Brief, never the other way round.
        #expect(submitted.productionRouting != nil)
        var earlier = submitted
        earlier.resolution = "480p"
        try TakeRepairPlan.validateChange(from: earlier, to: submitted, operation: .reroll, revision: .v3_6_0)
        #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: submitted, to: earlier, operation: .reroll, revision: .v3_6_0) }
    }

    private func approveUpToRender(in context: ProductionPlanningAcceptanceFixture.Context) async throws {
        try await Planning.approve("shotlist", in: context)
        try await Planning.prepareImportedSanity(in: context)
        try await Planning.approve("sanity", in: context)
        try await Planning.prepareEmptyFrames(in: context)
        try await Planning.approve("frames", in: context)
        let review = try await Planning.captureReview(in: context)
        _ = try await PipelineRenderReviewWriter.recordNativeReview(snapshot: review, findings: [], editor: context.editor)
        try await Planning.approve("render_review", in: context)
    }

    @Test func theShotListRefusesARouteWithItsCause() async throws {
        let project = try await makeProject()
        defer { project.context.document.close() }
        let imageToVideo = "bytedance/seedance-2.5/image-to-video"
        let unsupported = await project.refusal("write_shotlist", try arguments(project, modelID: imageToVideo))
        #expect(unsupported.contains("\(imageToVideo) does not take the references or settings of this shot: "))
        #expect(unsupported.contains("choose a model that takes them"))
        let args = try arguments(project, modelID: Self.modelID)
        project.providers.activation = ProviderActivation(active: [])
        let switchedOff = await project.refusal("write_shotlist", args)
        #expect(switchedOff.contains("fal.ai is switched off"))
    }

    private func load(_ entries: [CatalogEntry], into project: Fixture) {
        let catalog = ModelCatalog()
        catalog.load(entries: entries)
        project.providers.catalog = catalog
        project.context.editor.generationBatchCoordinator.modelCatalog = catalog
    }

    private func makeProject() async throws -> Fixture {
        let original = try await Planning.makeScript(presentation: .editorSession, finalResolution: .res720p)
        let editor = original.editor, root = original.dataRoot
        do {
            let providers = Providers()
            editor.generationBatchCoordinator.modelCatalog = providers.catalog
            editor.generationBatchCoordinator.providerActivation = { providers.activation }
            let executor = ToolExecutor(editor: editor, providerActivation: { providers.activation }, modelCatalog: providers.catalog,
                productionRouteCandidates: { providers.catalog.productionRouteCandidates(activation: $0) }, catalogReadiness: { true },
                modelAvailability: ModelAvailabilityGate(), isModelEnabled: { _ in true },
                generationQuoteLoader: { _, input in
                    providers.priced.append(input)
                    return GenerationPackageFixture.money(0.1)
                })
            let context = Planning.Context(document: original.document, packageURL: original.packageURL,
                dataRoot: root, executor: executor, presentation: .editorSession)
            try await Planning.approve("script", in: context)
            _ = try await Planning.writeStoryboard(in: context)
            _ = try await Planning.attachSketches(in: context)
            try await Planning.approve("storyboard", in: context)
            _ = try await Planning.writeShotPlanning(in: context)
            try await Planning.approve("shot_planning", in: context)
            let requests = try await writeBible(in: context) + mediaReferences(dataRoot: root)
            let text = try await Planning.run("prepare_production_assets", args: ["assets": requests], in: context)
            let prepared = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            let nodes = try JSONDecoder().decode([AssetGraphNodeV1].self,
                from: JSONSerialization.data(withJSONObject: try #require(prepared["assets"])))
            try await Planning.approve("bible", in: context)
            return Fixture(context: context, providers: providers, assets: nodes)
        } catch {
            original.document.close()
            throw error
        }
    }

    private func writeBible(in context: ProductionPlanningAcceptanceFixture.Context) async throws -> [[String: Any]] {
        func stage(_ source: [String: Any], leaf: String) async throws -> String {
            var args = source
            args["to"] = "bible/refs/" + leaf
            let text = try await Planning.run("copy_project_file", args: args, in: context)
            let copy = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            return try #require(copy["to"] as? String)
        }
        func confirmed(_ role: ConfirmedIdentityAssetRoleV1, id: String, name: String, width: Int) async throws -> String {
            let path = "import/\(role.rawValue)s/\(id)/reference.png"
            _ = try ProjectLocalFile.ensureDirectory((path as NSString).deletingLastPathComponent, dataRoot: context.dataRoot)
            try ProductionFramesFixture.writeImage(width: width, to: context.dataRoot.appendingPathComponent(path))
            try ConfirmedIdentityAssetStoreV1.recordIntake(role: role, identityName: name, identitySlug: id,
                paths: [path], dataRoot: context.dataRoot)
            return try await stage(["from": path], leaf: id + "/reference.png")
        }
        let hero = try await confirmed(.character, id: "hero", name: "Hero", width: 320)
        let plaza = try await confirmed(.location, id: "plaza", name: "Plaza", width: 300)
        let file = FrameInventory.projectHome(of: context.dataRoot).appendingPathComponent(Project.mediaDirectoryName)
            .appendingPathComponent("lantern.png")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ProductionFramesFixture.writeImage(width: 280, to: file)
        let generated = MediaAsset(url: file, type: .image, name: "Lantern", generationInput: GenerationInput(
            prompt: "A red and blue paper lantern.", model: "fal-ai/nano-banana", duration: 0, aspectRatio: "16:9"))
        context.editor.mediaAssets.append(generated)
        let lantern = try await stage(["media": generated.id], leaf: "lantern/reference.png")
        try await ImageVerdictFixture.recordMatches([(media: generated.id,
            subject: .init(kind: .prop, entityID: "lantern", name: "Lantern", view: "closed"))], in: context)

        func entity(_ id: String, _ name: String, _ prompt: String, view: String, path: String) -> [String: Any] {
            ["id": id, "name": name, "visual_prompt": prompt, "attributes": [], "reference_images": [],
             "sheets": [["view": view, "path": path]]]
        }
        var place = entity("plaza", "Plaza", "A pale empty plaza.", view: "wide", path: plaza)
        place["view_purpose"] = [["view": "wide", "purpose": "The whole plaza."]]
        place["zones"] = []
        place["scene3d"] = ["panorama": "", "provider": "", "povs": []]
        let design = try YAMLArtifactStore(dataRoot: context.dataRoot).load(ProductionDesign.self, at: PipelineLayout.productionDesignFile)
        try await Planning.run("write_bible", args: [
            "look": try Planning.object(LookGuide(style: "Minimal abstract compositions", lightingAnchor: design.lightingAnchor)),
            "characters": [entity("hero", "Hero", "A tall figure in a red coat.", view: "front", path: hero)],
            "ensembles": [], "props": [entity("lantern", "Lantern", "A paper lantern.", view: "closed", path: lantern)],
            "locations": [place]], in: context)
        return [("hero", "front", hero), ("plaza", "wide", plaza), ("lantern", "closed", lantern)].map { id, view, path in
            ["path": path, "modality": "image", "entity_id": id, "view_id": view,
             "allowed_use_ids": [CoreReferenceSemanticJobIDV1.referenceAnchor]]
        }
    }

    private func mediaReferences(dataRoot: URL) async throws -> [[String: Any]] {
        _ = try ProjectLocalFile.ensureDirectory("import/references", dataRoot: dataRoot)
        let motion = "import/references/motion.mov", voice = "import/references/voice.wav"
        _ = try await Planning.makeSourceVideo(destination: dataRoot.appendingPathComponent(motion))
        try FullflowAcceptanceFixture.writeTone(to: dataRoot.appendingPathComponent(voice), duration: 4)
        return [["path": motion, "modality": "video", "allowed_use_ids": [CoreReferenceSemanticJobIDV1.motionReference]],
                ["path": voice, "modality": "audio", "allowed_use_ids": [CoreReferenceSemanticJobIDV1.voiceReference]]]
    }

    private func arguments(_ project: Fixture, modelID: String, resolution: String? = "720p") throws -> [String: Any] {
        let root = project.context.dataRoot
        let candidate = try #require(project.providers.catalog.productionRouteCandidates(activation: project.providers.activation)
            .first { $0.modelID == modelID && $0.candidate.providerActivated })
        let mode = try #require(candidate.candidate.inputSlots.first?.modeIDs.first)
        let slots: [AssetPhysicalModalityV1: String] = [.image: CoreReferenceInputSlotIDV1.referenceImage,
            .video: CoreReferenceInputSlotIDV1.referenceVideo, .audio: CoreReferenceInputSlotIDV1.referenceAudio]
        let prepared = try PipelineShotPlanningPromotionStore.requirePreparation(dataRoot: root)
        let board = try PlanningWriterIO.storyboard(dataRoot: root)
        let shots = try board.timing.shots.map { planned -> PipelineProductionPlanWriter.ShotProposal in
            let demands = try project.assets.enumerated().map { index, asset in
                ReferenceDemandV1(id: "reference-\(index)-\(planned.id)", assetID: asset.id, modality: asset.modality,
                    semanticJobID: try #require(asset.allowedUseIDs.first), isRequired: true, priority: index,
                    inputSlotID: try #require(slots[asset.modality]), modeID: mode)
            }
            let action = board.storyboard.steps.filter { planned.stepIDs.contains($0.id) }.map(\.action).joined(separator: "\n")
            let shot = ExecutionShotV1(id: planned.id, sourceMode: .generated,
                startState: .init(summary: "The pale background is unobstructed."),
                endState: .init(summary: "The approved coloured shape fills its planned composition."),
                primaryAction: action, camera: .init(movementID: "static", framingID: planned.framing.scale), renderability: .green,
                acceptance: [.init(id: "composition", requirement: "Preserve the approved shape, colour and framing.", severity: "error")],
                generationRequirement: .init(modalityID: "video", modeIDs: [mode], visibleEntityCount: 1,
                    identityLockAssetIDs: project.assets.filter { ["hero", "lantern"].contains($0.entityID) }.map(\.id),
                    referenceDemandIDs: demands.map(\.id), duration: .init(preferredSeconds: 8, minimumSeconds: 8, maximumSeconds: 8),
                    resolution: resolution, aspectRatio: "16:9"))
            return .init(execution: shot, nativeDurationTicks: 8 * board.timing.timebase.ticksPerSecond,
                sourceInTicks: board.timing.timebase.ticksPerSecond, sourceInputRange: nil, coreInputs: .init(),
                referenceDemands: demands, selectedModelID: modelID, selectedOffering: candidate.candidate.capabilities.offering)
        }
        let proposal = PipelineProductionPlanWriter.Proposal(expectedDraftFingerprint: prepared.draft.sha256,
            expectedAssetGraphFingerprint: prepared.graph.sha256, shots: shots,
            sceneContinuity: try Planning.sceneContinuity(in: project.context))
        return ["origin": "agentProposal", "proposal": try Planning.object(proposal)]
    }
}
