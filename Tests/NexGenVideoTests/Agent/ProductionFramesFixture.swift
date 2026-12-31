import CoreGraphics
import Foundation
@testable import NexGenEngine
import Testing
@testable import NexGenVideo

/// A production project in Frames with two planned stills. Images arrive as completed host generations; no provider is called.
@MainActor
struct ProductionFramesFixture {
    private typealias Planning = ProductionPlanningAcceptanceFixture
    private static let modelID = "fal-ai/nano-banana"

    let context: ProductionPlanningAcceptanceFixture.Context
    private let catalog: ModelCatalog

    var editor: EditorViewModel { context.editor }
    var root: URL { context.dataRoot }
    var home: URL { FrameInventory.projectHome(of: root) }

    /// The default pin audits an image before it is recorded; 3.8.2 audits recorded stills only.
    static func make(knowledge: ProductionKnowledgeRevisionV1 = .v3_6_0) async throws -> Self {
        let original = try await Planning.makePromotion(presentation: .editorSession, knowledge: knowledge)
        let catalog = ModelCatalog()
        catalog.load(entries: ModelCatalog.launchEntries)
        let activation = ProviderActivation(active: [.init(provider: .fal, transport: .api)])
        original.editor.generationBatchCoordinator.modelCatalog = catalog
        original.editor.generationBatchCoordinator.providerActivation = { activation }
        let executor = ToolExecutor(editor: original.editor, providerActivation: { activation }, modelCatalog: catalog,
            productionRouteCandidates: { catalog.productionRouteCandidates(activation: $0) }, catalogReadiness: { true },
            modelAvailability: ModelAvailabilityGate(), isModelEnabled: { _ in true })
        let context = Planning.Context(document: original.document, packageURL: original.packageURL,
            dataRoot: original.dataRoot, executor: executor, presentation: .editorSession)
        do {
            try await Planning.approve("shotlist", in: context)
            try await Planning.run("run_sanity", args: [:], in: context)
            try await Planning.approve("sanity", in: context)
            try await Planning.run("run_phase", args: ["phase": "frames"], in: context)
        } catch {
            context.document.close()
            throw error
        }
        return Self(context: context, catalog: catalog)
    }

    func call(_ tool: String, _ args: [String: Any]) async -> ToolResult {
        await context.executor.execute(name: tool, args: args)
    }

    func object(_ tool: String, _ args: [String: Any]) async throws -> [String: Any] {
        let result = await call(tool, args)
        let text = result.content.compactMap { if case .text(let value) = $0 { value } else { nil } }.joined(separator: "\n")
        try #require(!result.isError, "\(tool): \(text)")
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    /// The next image the Frames tool asks for, generated `width` × 180.
    func generateNextImage(width: Int) async throws -> (shotID: String, asset: MediaAsset) {
        let pending = try await object("next_render_shot", ["phase": "frames"])
        let shotID = try #require(pending["shot_id"] as? String)
        let intent = try #require(pending["visual_prompt"] as? String)
        #expect(pending["role"] as? String == "start")
        let compiled = try await object("compile_prompt", ["intent": intent, "shotId": shotID,
            "model": Self.modelID, "frameRole": "start"])
        let prompt = try #require(compiled["compiledPrompt"] as? String)
        let token = try #require(compiled["compileToken"] as? String)
        let binding = try #require(PromptCompiler.rememberedBinding(token: token, text: prompt, modelId: Self.modelID))
        let plan = try await PipelineProductionPromptCompiler.framePlan(shotID: shotID, modelID: Self.modelID,
            dataRoot: root, catalog: catalog, frameRole: "start")
        #expect(plan.bindings.isEmpty)
        var input = GenerationInput(prompt: prompt, model: Self.modelID, duration: 0, aspectRatio: "16:9")
        input.intent = intent
        input.promptShotId = shotID
        input.promptShotFingerprint = binding.shotFingerprint
        input.frameReferencePlan = plan
        input.referenceReceipts = []
        return (shotID, try await complete(input, binding: binding, width: width))
    }

    private func complete(_ request: GenerationInput, binding: PromptBinding, width: Int) async throws -> MediaAsset {
        var input = request
        let target = ResolvedGenerationTarget(modelId: input.model, provider: .fal, endpoint: input.model, binding: nil)
        let package = try GenerationPackageV1(payload: .init(target: target, modality: "image", operation: "generate_image",
            intent: input.intent ?? "", prompt: input.prompt, promptRevisionID: PipelineRenderTakeStore.promptRevision(input),
            generationInput: GenerationPackageV1.normalized(input), binding: binding,
            compilerInputsSHA256: binding.compilerInputsSHA256 ?? "none", recipe: nil, repairPlanID: nil,
            destination: .init(.mediaLibrary(folderId: nil), editor: editor), outputCount: 1, references: [], referenceRoles: [],
            requestParametersJSON: "{}", routing: nil, routeReceipt: .init(target: target, checks: [], capabilitySnapshot: nil),
            estimate: GenerationPackageFixture.money(), pricingFailure: nil))
        try package.persist(editor: editor)
        let transaction = UUID().uuidString
        input.generationPackageID = package.id
        input.spendTransactionId = transaction
        input.createdAt = Date()
        let asset = try addImage(width: width, name: "generated-\(transaction).png", input: input)
        editor.generationLog.entries.append(.init(model: input.model, costCredits: nil, createdAt: input.createdAt,
            spendTransactionId: transaction))
        for kind in [GenerationSpendEvent.Kind.reserved, .submitted] {
            editor.generationLog.spendEvents.append(.init(transactionId: transaction, kind: kind, model: input.model,
                provider: target.provider, transport: target.transport, endpoint: target.endpoint, generationPackageID: package.id))
        }
        try await GenerationOutputReceipt.record(asset: asset, editor: editor)
        return asset
    }

    func addImage(width: Int, name: String, input: GenerationInput? = nil) throws -> MediaAsset {
        let file = home.appendingPathComponent(Project.mediaDirectoryName).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.writeImage(width: width, to: file)
        let asset = MediaAsset(url: file, type: .image, name: name, generationInput: input)
        editor.mediaAssets.append(asset)
        return asset
    }

    /// `width` × 180, red on the left half and blue on the right half.
    static func writeImage(width: Int, to file: URL) throws {
        let height = 180
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        try FrameRasterizer.savePNG(#require(context.makeImage()), to: file)
    }

    /// Audits `image`, or the recorded copy of it at `path`.
    func audit(shotID: String, image: MediaAsset, path: String? = nil, overall: String = "clean",
               change: (inout [String: [String: String]]) -> Void = { _ in }) async throws -> ToolResult {
        var checks = Dictionary(uniqueKeysWithValues: standardAuditCheckKeys.map {
            ($0, ["status": "clean", "observed": "Two flat colour fields fill the picture.", "note": ""])
        })
        change(&checks)
        let seen = try await object("inspect_media", ["mediaRef": image.id])
        var args: [String: Any] = ["shot_id": shotID, "role": "start", "auditor": "fixture observer", "overall": overall,
            "checks": checks, "path": path ?? FrameInventory.relativePath(of: image.url, to: home)]
        args["observation_receipt"] = seen["observationReceipt"]
        return await call("save_frame_audit", args)
    }
}
