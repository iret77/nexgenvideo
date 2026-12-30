import CryptoKit
import Foundation
import NexGenEngine

/// What a request sends beside its prompt, bound at compile time. A shot's and a sketch's references keep their plan's proof.
struct CompileRequestInputsV1: Codable, Sendable, Equatable {
    struct Reference: Codable, Sendable, Equatable {
        static let timelineRole = "timeline_span"

        let role: String
        let id: String
        let sha256: String
        var startFrame: Int? = nil
        var endFrame: Int? = nil
        /// The frame rate the frames are counted in.
        var fps: Int? = nil
    }

    var schema = "compile-request-inputs/v1"
    let lyricsSHA256: String?
    let styleInstructionsSHA256: String?
    let references: [Reference]

    /// Nil when the request sends nothing beside its prompt.
    init?(lyrics: String?, styleInstructions: String?, references: [Reference]) {
        func digest(_ text: String?) -> String? {
            text.flatMap { $0.isEmpty ? nil : FileDigest.sha256(of: Data($0.utf8)) }
        }
        lyricsSHA256 = digest(lyrics)
        styleInstructionsSHA256 = digest(styleInstructions)
        self.references = references
        guard lyricsSHA256 != nil || styleInstructionsSHA256 != nil || !references.isEmpty else { return nil }
    }

    func covers(_ receipts: [GenerationReferenceReceipt]) -> Bool {
        let bound = Set(references.map(\.sha256))
        return references.contains { $0.role == Reference.timelineRole }
            || receipts.allSatisfy { bound.contains($0.sourceSHA256) }
    }
}

struct PromptBinding: Codable, Sendable, Equatable {
    let projectKey: String
    let shotId: String
    let shotFingerprint: String
    let routeArtifactSHA256: String
    let requirementSHA256: String
    let capabilitiesSHA256: String
    let routeSHA256: String
    let referencePlanSHA256: String
    let orderedBindingsSHA256: String
    let styleFingerprint: String
    let compilerInputsSHA256: String?
    let promptDialectID: String
    let promptDialectVersion: Int
    let frameReferencePlanSHA256: String
    private(set) var promptIRSHA256: String
    let frameRole: String?
    /// Schema v2 compile identity: the digest of the projection a video prompt was compiled
    /// under (revision, steering and technique;
    /// `ProductionCompiledPromptStore.projectionSHA256`). It binds the compile token and the compiled
    /// record's address. Nil, and absent from the encoded bytes, for every image and audio compile.
    private(set) var projectionSHA256: String?
    /// Lyrics, style instructions and references this request was compiled with; absent from the encoded bytes without any.
    private(set) var requestInputs: CompileRequestInputsV1?

    private enum CodingKeys: String, CodingKey {
        case projectKey, shotId, shotFingerprint, routeArtifactSHA256
        case requirementSHA256, capabilitiesSHA256, routeSHA256
        case referencePlanSHA256, orderedBindingsSHA256, styleFingerprint
        case compilerInputsSHA256, promptDialectID, promptDialectVersion
        case frameReferencePlanSHA256
        case promptIRSHA256, frameRole, projectionSHA256, requestInputs
    }

    init(
        projectKey: String,
        shotId: String,
        shotFingerprint: String,
        routeArtifactSHA256: String = "none",
        requirementSHA256: String = "none",
        capabilitiesSHA256: String = "none",
        routeSHA256: String = "none",
        referencePlanSHA256: String = "none",
        orderedBindingsSHA256: String = "none",
        styleFingerprint: String = "none",
        compilerInputsSHA256: String? = "none",
        promptDialectID: String = "none",
        promptDialectVersion: Int = 0,
        frameReferencePlanSHA256: String = "none",
        promptIRSHA256: String = "none",
        frameRole: String? = nil,
        projectionSHA256: String? = nil,
        requestInputs: CompileRequestInputsV1? = nil
    ) {
        self.projectKey = projectKey
        self.shotId = shotId
        self.shotFingerprint = shotFingerprint
        self.routeArtifactSHA256 = routeArtifactSHA256
        self.requirementSHA256 = requirementSHA256
        self.capabilitiesSHA256 = capabilitiesSHA256
        self.routeSHA256 = routeSHA256
        self.referencePlanSHA256 = referencePlanSHA256
        self.orderedBindingsSHA256 = orderedBindingsSHA256
        self.styleFingerprint = styleFingerprint
        self.compilerInputsSHA256 = compilerInputsSHA256
        self.promptDialectID = promptDialectID
        self.promptDialectVersion = promptDialectVersion
        self.frameReferencePlanSHA256 = frameReferencePlanSHA256
        self.promptIRSHA256 = promptIRSHA256
        self.frameRole = frameRole
        self.projectionSHA256 = projectionSHA256
        self.requestInputs = requestInputs
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            projectKey: try values.decode(String.self, forKey: .projectKey),
            shotId: try values.decode(String.self, forKey: .shotId),
            shotFingerprint: try values.decode(String.self, forKey: .shotFingerprint),
            routeArtifactSHA256: try values.decodeIfPresent(String.self, forKey: .routeArtifactSHA256) ?? "none",
            requirementSHA256: try values.decodeIfPresent(String.self, forKey: .requirementSHA256) ?? "none",
            capabilitiesSHA256: try values.decodeIfPresent(String.self, forKey: .capabilitiesSHA256) ?? "none",
            routeSHA256: try values.decodeIfPresent(String.self, forKey: .routeSHA256) ?? "none",
            referencePlanSHA256: try values.decodeIfPresent(String.self, forKey: .referencePlanSHA256) ?? "none",
            orderedBindingsSHA256: try values.decodeIfPresent(String.self, forKey: .orderedBindingsSHA256) ?? "none",
            styleFingerprint: try values.decodeIfPresent(String.self, forKey: .styleFingerprint) ?? "none",
            compilerInputsSHA256: try values.decodeIfPresent(String.self, forKey: .compilerInputsSHA256) ?? "none",
            promptDialectID: try values.decodeIfPresent(String.self, forKey: .promptDialectID) ?? "none",
            promptDialectVersion: try values.decodeIfPresent(Int.self, forKey: .promptDialectVersion) ?? 0,
            frameReferencePlanSHA256: try values.decodeIfPresent(
                String.self,
                forKey: .frameReferencePlanSHA256
            ) ?? "none",
            promptIRSHA256: try values.decodeIfPresent(
                String.self,
                forKey: .promptIRSHA256
            ) ?? "none",
            frameRole: try values.decodeIfPresent(String.self, forKey: .frameRole),
            projectionSHA256: try values.decodeIfPresent(String.self, forKey: .projectionSHA256),
            requestInputs: try values.decodeIfPresent(CompileRequestInputsV1.self, forKey: .requestInputs)
        )
    }

    static let free = PromptBinding(
        projectKey: "none",
        shotId: "none",
        shotFingerprint: "none"
    )
}

/// The mandatory prompt GATE (Epic #98 / issue #100): every prompt bound for a content model passes
/// through here. User chat input — and the agent's own phrasing — is *intent*, never a raw model
/// prompt; NGV's value is that several cheap LLM turns prepare the input before one expensive content
/// render.
///
/// Composition (translate → merge locked ledger directives → build the provider prompt → lint) now
/// lives in `PromptComposer` (the engine path, concept §5). This file is only the gate: mint a
/// process-stable token over a compiled prompt, validate it, and enforce that generate_* callers
/// carry one (or the pro raw-prompt escape). Raw sends exist only behind the pro toggle.
struct CompiledPrompt: Sendable {
    let text: String
    let token: String
    let notes: [String]
    let binding: PromptBinding
    let sourceIRData: Data?
    /// The knowledge projection of a compiled video prompt; nil for other modalities.
    let projection: VideoPromptProjectionV1?

    init(text: String, token: String, notes: [String], binding: PromptBinding, sourceIRData: Data? = nil,
         projection: VideoPromptProjectionV1? = nil) {
        self.text = text
        self.token = token
        self.notes = notes
        self.binding = binding
        self.sourceIRData = sourceIRData
        self.projection = projection
    }
}

enum PromptCompiler {
    private struct CompileRecipe: Sendable {
        let intent: String
        let modelId: String
        let modality: PromptComposer.Modality
        let aspectRatio: String
        let durationSeconds: Double?
        let setting: String
        let lighting: String
        let style: String
        let medium: String
        let preserveComposition: Bool
        let binding: PromptBinding
        var steering: [PromptSteeringV1] = []
        var referencePlan: FrameReferencePlanV1? = nil
        var subjects: [LedgerDirectives.ShotRefs] = []
        var content: String? = nil
    }

    /// Settings → Providers "Raw prompts (pro)". Off by default — the gate is the default path.
    static let rawPromptsDefaultsKey = "allowRawPrompts"

    static var rawPromptsAllowed: Bool {
        UserDefaults.standard.bool(forKey: rawPromptsDefaultsKey)
    }

    /// Process-stable salt: a compileToken can only come from compile_prompt in this app run —
    /// the agent cannot fabricate one to sneak an uncompiled prompt past the gate.
    private static let salt = UUID().uuidString
    @MainActor private static var recipesByToken: [String: CompileRecipe] = [:]
    @MainActor private static var recipeOrder: [String] = []
    private static let maxRememberedRecipes = 128

    /// Per-model prompt length caps. Runway's promptText is hard-capped at 1000 chars (verified
    /// against their SDK); other providers get a generous but finite bound.
    static func lengthCap(modelId: String) -> Int {
        modelId.hasPrefix("runway/") ? 1000 : 2500
    }

    /// The boundary a planned production image shows, from frameRole or its exact intent. Nil for any other compile.
    @MainActor
    static func boundaryRole(intent: String, requestedRole: String?, shotId: String, modality: PromptComposer.Modality,
                             editor: EditorViewModel?) throws -> String? {
        let workflow = try PipelineProductionPromptCompiler.workflow(editor: editor)
        guard workflow != nil, shotId != "none", case .image = modality else {
            guard requestedRole == nil else { throw ToolError("frameRole is only available for a planned production boundary image.") }
            return nil
        }
        guard let root = editor?.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return nil }
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: root)
        guard let planned = projection.shots.first(where: { $0.id == shotId }) else {
            throw ToolError("Compile the exact start or end boundary intent returned by next_render_shot for this production image.")
        }
        return try PipelineProductionFramesWriter.boundaryRole(intent: intent, requestedRole: requestedRole,
            shot: planned, requiredRoles: projection.requiredFrameRoles(for: shotId), endBoundary: projection.endFrameBoundaries[shotId])
    }

    /// Compile intent → model-ready prompt via the engine composer, then mint the gate token over the
    /// result. Free and still intent must already be English; a planned video replaces caller action
    /// with the current production plan before linting. `modality` selects the engine builder; callers
    /// that only know a model id resolve it via `modalityForModel`.
    @MainActor
    static func compile(
        intent: String,
        modelId: String,
        modality: PromptComposer.Modality,
        aspectRatio: String = "",
        durationSeconds: Double? = nil,
        editor: EditorViewModel?,
        setting: String = "",
        lighting: String = "",
        style: String = "",
        medium: String = "",
        shotId: String = "none",
        shot: PromptComposer.ShotProjection? = nil,
        preserveCompositionOverride: Bool? = nil,
        modelCatalog: ModelCatalog = .shared,
        revalidate: (@MainActor @Sendable () throws -> Void)? = nil,
        frameRole requestedFrameRole: String? = nil,
        beforePublication: (@MainActor @Sendable () async throws -> Void)? = nil,
        steering: [PromptSteeringV1] = [],
        referencePlan: FrameReferencePlanV1? = nil,
        subjects: [LedgerDirectives.ShotRefs] = [],
        content: String? = nil,
        requestInputs: CompileRequestInputsV1? = nil
    ) async throws -> CompiledPrompt {
        try Task.checkCancellation()
        try revalidate?()
        let workflowBefore = try PipelineProductionPromptCompiler.workflow(editor: editor)
        let frameRole = try boundaryRole(intent: intent, requestedRole: requestedFrameRole, shotId: shotId, modality: modality, editor: editor)
        var productionShot = shot
        var aspectRatio = aspectRatio, durationSeconds = durationSeconds, steering = steering
        if let frameRole, let root = editor?.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) {
            productionShot = try PipelineProductionPromptCompiler.shotProjection(shotID: shotId, dataRoot: root, boundaryRole: frameRole)
        }
        guard shotId == "none" || shot != nil else {
            throw ToolError(
                "Shot-bound compilation requires the current shot projection."
            )
        }
        if workflowBefore != nil, shotId != "none", case .video = modality, let editor,
           let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) {
            let plan = try ProductionPlanningLineageV2.projection(dataRoot: root)
            guard let planned = plan.shots.first(where: { $0.id == shotId }), let timing = plan.timing(for: shotId) else {
                throw ToolError("The production shot has no exact timing.")
            }
            // Every caller compiles a planned video with the format and length of the plan and the steering of its review.
            aspectRatio = planned.generationRequirement?.aspectRatio ?? ""
            durationSeconds = plan.timebase.seconds(for: timing.nativeDurationTicks ?? timing.durationTicks)
            let reviewed = try RenderReviewSteering.current(planned, dataRoot: root)
            guard try steering.isEmpty || PromptSteeringV1.canonical(steering) == reviewed else {
                throw ToolError("The steering of a planned shot is part of its reviewed prompt, and this one differs from it. "
                    + "Renew the Render Review of this shot: call get_render_review_inputs with this steering for shot_id \(shotId). "
                    + "If Render Review is already approved, rewind to render_review first.")
            }
            steering = reviewed
            if plan.chains.allSatisfy({ $0.shotID != shotId }) {
                _ = try await PipelineProductionInputMaterializer.prepare(shotID: shotId, editor: editor, catalog: modelCatalog,
                    revalidate: revalidate)
                try Task.checkCancellation()
                try revalidate?()
            }
        }
        if shotId != "none", case .image = modality, let shot {
            try validateImageShotSourceContract(sourceMode: shot.sourceMode)
        }
        let binding = try await currentBinding(
            editor: editor,
            shotId: shotId,
            modality: modality,
            modelId: modelId,
            modelCatalog: modelCatalog, frameRole: frameRole
        )
        try Task.checkCancellation()
        try revalidate?()
        let videoContext: PromptComposer.VideoContext?
        let imageContext: PromptComposer.ImageContext?
        var omittedReferences: [String] = []
        if case .video = modality {
            videoContext = try currentVideoContext(
                editor: editor,
                shotId: shotId,
                modelId: modelId,
                expectedBinding: binding,
                modelCatalog: modelCatalog
            )
        } else {
            videoContext = nil
        }
        if case .image = modality, shotId == "none", let referencePlan {
            guard referencePlan.isExecutable else { throw ToolError("The reference plan of this image is not executable.") }
            imageContext = PromptComposer.ImageContext(references: referencePlan.bindings, isSketch: true)
        } else if case .image = modality,
           let plan = try await currentFrameReferencePlan(
               editor: editor,
               shotId: shotId,
               modelId: modelId,
               modelCatalog: modelCatalog, frameRole: frameRole
           ) {
            try Task.checkCancellation()
            try revalidate?()
            guard plan.fingerprint == binding.frameReferencePlanSHA256 else {
                throw ToolError(
                    "The frame reference plan changed during prompt compilation. Compile the current shot again."
                )
            }
            imageContext = PromptComposer.ImageContext(
                references: plan.bindings
            )
            omittedReferences = plan.optionalDrops.map {
                "The model accepts \(plan.maxReferenceImages) reference images. Omitted optional reference: \($0.role) \($0.entityID) \($0.viewID)."
            }
        } else {
            imageContext = nil
        }
        try Task.checkCancellation()
        try revalidate?()
        let preserveComposition = preserveCompositionOverride
            ?? preservesComposition(modelId: modelId, modelCatalog: modelCatalog)
        let composed = try await PromptComposer.compose(
            intent: intent,
            modality: modality,
            modelId: modelId,
            aspectRatio: aspectRatio,
            durationSeconds: durationSeconds,
            projectDir: editor?.workingRoot,
            setting: setting,
            lighting: lighting,
            style: style,
            medium: medium,
            shot: productionShot,
            preserveComposition: preserveComposition,
            videoContext: videoContext,
            imageContext: imageContext,
            capturesImageIR: workflowBefore != nil,
            steering: steering,
            subjects: subjects,
            content: content
        )
        try await beforePublication?()
        try Task.checkCancellation()
        try revalidate?()
        guard try PipelineProductionPromptCompiler.workflow(editor: editor) == workflowBefore,
              try await currentBinding(
            editor: editor,
            shotId: shotId,
            modality: modality,
            modelId: modelId,
            modelCatalog: modelCatalog, frameRole: frameRole
        ) == binding else {
            throw ToolError(
                "The project direction changed during prompt compilation. Compile the current shot again."
            )
        }
        try Task.checkCancellation()
        try revalidate?()
        let projectionSHA256 = try ProductionCompiledPromptStore.projectionSHA256(composed.projection)
        let compiledBinding = binding.withPromptIRSHA256(
            composed.sourceIRSHA256 ?? "none"
        ).withProjectionSHA256(projectionSHA256).withRequestInputs(requestInputs)
        let compiled = CompiledPrompt(
            text: composed.text,
            token: token(
                for: composed.text,
                modelId: modelId,
                binding: compiledBinding
            ),
            notes: composed.notes + omittedReferences,
            binding: compiledBinding, sourceIRData: composed.sourceIRData, projection: composed.projection)
        if let root = editor?.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
           workflowBefore != nil, modality.usesVisualStyle {
            let project = try YAMLArtifactStore(dataRoot: root).load(ProjectMeta.self, at: PipelineLayout.projectFile)
            let kind: String
            switch modality { case .video: kind = "video"; case .image: kind = "image"; case .audio: kind = "audio"; case .music: kind = "music" }
            try Task.checkCancellation()
            try revalidate?()
            _ = try ProductionCompiledPromptStore.record(compiled, modelID: modelId, modality: kind,
                projectID: project.project, dataRoot: root)
        }
        remember(
            compiled,
            recipe: CompileRecipe(
                intent: intent,
                modelId: modelId,
                modality: modality,
                aspectRatio: aspectRatio,
                durationSeconds: durationSeconds,
                setting: setting,
                lighting: lighting,
                style: style,
                medium: medium,
                preserveComposition: preserveComposition,
                binding: compiledBinding,
                steering: steering,
                referencePlan: referencePlan,
                subjects: subjects,
                content: content
            )
        )
        return compiled
    }

    /// Recompile remembered gated intent for a user-selected model without accepting arbitrary text.
    @MainActor
    static func recompile(
        token: String,
        text: String,
        for modelId: String,
        editor: EditorViewModel?,
        allowCurrentRoutingChange: Bool = false,
        preserveCompositionOverride: Bool? = nil,
        modelCatalog: ModelCatalog = .shared,
        referencePlan: FrameReferencePlanV1? = nil
    ) async throws -> CompiledPrompt {
        guard let recipe = recipesByToken[token],
              validate(
                token: token,
                text: text,
                modelId: recipe.modelId,
                binding: recipe.binding
              ) else {
            throw ToolError("The compiled prompt can no longer be adapted to another model.")
        }
        let current = try await currentBinding(
            editor: editor,
            shotId: recipe.binding.shotId,
            modality: recipe.modality,
            modelId: allowCurrentRoutingChange ? modelId : recipe.modelId,
            modelCatalog: modelCatalog, frameRole: recipe.binding.frameRole
        )
        guard current.matchesCurrentState(of: recipe.binding)
                || (allowCurrentRoutingChange
                    && current.hasSameShotPlan(as: recipe.binding)) else {
            throw ToolError("The project changed while the generation approval was open. Compile the current shot again.")
        }
        return try await compile(
            intent: recipe.intent,
            modelId: modelId,
            modality: recipe.modality,
            aspectRatio: recipe.aspectRatio,
            durationSeconds: recipe.durationSeconds,
            editor: editor,
            setting: recipe.setting,
            lighting: recipe.lighting,
            style: recipe.style,
            medium: recipe.medium,
            shotId: recipe.binding.shotId,
            shot: try currentShotProjection(editor: editor, shotId: recipe.binding.shotId),
            preserveCompositionOverride: preserveCompositionOverride,
            modelCatalog: modelCatalog, frameRole: recipe.binding.frameRole,
            steering: recipe.steering,
            referencePlan: referencePlan ?? recipe.referencePlan,
            subjects: recipe.subjects,
            content: recipe.content,
            requestInputs: recipe.binding.requestInputs
        )
    }

    @MainActor
    static func rememberedRecipe(token: String, text: String, modelId: String) -> GenerationCompileRecipe? {
        guard let recipe = recipesByToken[token], recipe.modelId == modelId,
              validate(token: token, text: text, modelId: modelId, binding: recipe.binding) else { return nil }
        return GenerationCompileRecipe(intent: recipe.intent, setting: recipe.setting, lighting: recipe.lighting,
            style: recipe.style, preserveComposition: recipe.preserveComposition, styleFingerprint: recipe.binding.styleFingerprint,
            medium: recipe.medium.isEmpty ? nil : recipe.medium,
            steering: recipe.steering.isEmpty ? nil : recipe.steering)
    }

    @MainActor
    static func rememberedCompositionModeMatches(
        token: String,
        text: String,
        modelId: String,
        preserveComposition: Bool
    ) -> Bool {
        guard let recipe = recipesByToken[token],
              recipe.modelId == modelId,
              recipe.preserveComposition == preserveComposition else {
            return false
        }
        return validate(
            token: token,
            text: text,
            modelId: recipe.modelId,
            binding: recipe.binding
        )
    }

    @MainActor
    private static func remember(_ compiled: CompiledPrompt, recipe: CompileRecipe) {
        recipesByToken[compiled.token] = recipe
        recipeOrder.removeAll { $0 == compiled.token }
        recipeOrder.append(compiled.token)
        while recipeOrder.count > maxRememberedRecipes {
            recipesByToken.removeValue(forKey: recipeOrder.removeFirst())
        }
    }

    /// Apply preservation during the initial compile only when every runnable exact endpoint agrees.
    /// A mixed logical model is normalized again against the exact approved endpoint before submission.
    @MainActor
    static func preservesComposition(
        modelId: String,
        modelCatalog: ModelCatalog = .shared
    ) -> Bool {
        preservesComposition(
            bindings: ProviderManifest.bindings(
                forModelId: modelId,
                catalog: modelCatalog
            ),
            activation: .current()
        )
    }

    nonisolated static func preservesComposition(
        bindings: [ProviderBinding],
        activation: ProviderActivation
    ) -> Bool {
        let modes = bindings.compactMap { binding -> Bool? in
            guard activation.isActive(binding.provider, binding.transport),
                  let capabilities = binding.resolvedVideoCapabilities,
                  capabilities.contractViolation == nil,
                  binding.productionInputPolicy == capabilities.inputPolicy else {
                return nil
            }
            return capabilities.inputPolicy.preservesSourceComposition
        }
        return !modes.isEmpty && modes.allSatisfy { $0 }
    }

    /// Resolve a model id to its composition modality (the `compile_prompt` tool only receives a model
    /// id). Video/image use the engine builders; everything audio-shaped composes as merged text.
    @MainActor
    static func modalityForModel(
        _ modelId: String, modelCatalog: ModelCatalog = .shared
    ) -> PromptComposer.Modality {
        if modelCatalog.video.contains(where: { $0.id == modelId }) { return .video }
        if modelCatalog.image.contains(where: { $0.id == modelId }) { return .image }
        if modelCatalog.audio.contains(where: { $0.id == modelId }) { return .audio }
        return .video
    }

    static func token(
        for text: String,
        modelId: String,
        binding: PromptBinding = .free
    ) -> String {
        var requestInputs = ""
        if let inputs = binding.requestInputs {
            var parts: [String] = [inputs.schema, inputs.lyricsSHA256 ?? "", inputs.styleInstructionsSHA256 ?? ""]
            for reference in inputs.references {
                let start = reference.startFrame.map { "\($0)" } ?? "", end = reference.endFrame.map { "\($0)" } ?? ""
                parts += [reference.role, reference.id, reference.sha256, start, end]
            }
            requestInputs = "inputs=" + parts.joined(separator: "\u{1F}") + "|"
        }
        let material = "\(salt)|\(binding.projectKey)|\(binding.shotId)|"
            + "\(binding.shotFingerprint)|\(binding.routeArtifactSHA256)|"
            + "\(binding.requirementSHA256)|\(binding.capabilitiesSHA256)|"
            + "\(binding.routeSHA256)|\(binding.referencePlanSHA256)|"
            + "\(binding.orderedBindingsSHA256)|\(binding.styleFingerprint)|\(binding.compilerInputsSHA256 ?? "none")|"
            + "\(binding.promptDialectID)|\(binding.promptDialectVersion)|"
            + "\(binding.frameReferencePlanSHA256)|\(binding.promptIRSHA256)|\(binding.frameRole ?? "none")|"
            + (binding.projectionSHA256.map { "projection=\($0)|" } ?? "")
            + "\(requestInputs)\(modelId)|\(text)"
        let digest = SHA256.hash(data: Data(material.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func validateImageShotSourceContract(
        sourceMode: SourceMode
    ) throws {
        guard sourceMode == .generated else {
            throw ToolError(
                "Only generated shots can use shot-bound image generation. "
                    + "Imported and AI-enhanced shots never enter Frames."
            )
        }
    }

    static func validate(
        token: String,
        text: String,
        modelId: String,
        binding: PromptBinding = .free
    ) -> Bool {
        token == self.token(
            for: text,
            modelId: modelId,
            binding: binding
        )
    }

    @MainActor
    static func rememberedBinding(
        token: String,
        text: String,
        modelId: String
    ) -> PromptBinding? {
        guard let recipe = recipesByToken[token],
              recipe.modelId == modelId,
              validate(
                  token: token,
                  text: text,
                  modelId: modelId,
                  binding: recipe.binding
              ) else {
            return nil
        }
        return recipe.binding
    }

    /// The model a remembered compile token was made for, when the token proves `text`.
    @MainActor
    static func rememberedModelID(token: String, text: String) -> String? {
        guard let recipe = recipesByToken[token],
              validate(token: token, text: text, modelId: recipe.modelId, binding: recipe.binding) else {
            return nil
        }
        return recipe.modelId
    }

    @MainActor
    static func currentBinding(
        editor: EditorViewModel?,
        shotId: String,
        modality: PromptComposer.Modality,
        modelId: String? = nil,
        modelCatalog: ModelCatalog = .shared,
        frameRole: String? = nil
    ) async throws -> PromptBinding {
        let root = editor?.workingRoot.flatMap {
            DataRootResolver.dataRoot(of: $0)
        }
        let projectKey = editor?.projectId ?? root?.standardizedFileURL
            .resolvingSymlinksInPath().path ?? "none"
        let styleFingerprint = try await Task.detached(priority: .utility) {
            guard modality.usesVisualStyle, let root, try ProductionStyleStoreV1.load(dataRoot: root) != nil else { return "none" }
            let snapshot = try ProductionStyleStoreV1.snapshot(dataRoot: root)
            return FileDigest.sha256(of: Data((snapshot.inputFingerprint + ":" + snapshot.artifactFingerprint).utf8))
        }.value
        let compilerInputsSHA256 = try await PromptComposer.inputFingerprint(projectDir: editor?.workingRoot)
        guard editor?.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) == root,
              (editor?.projectId ?? root?.standardizedFileURL.resolvingSymlinksInPath().path ?? "none") == projectKey else {
            throw ToolError("The active project changed while validating its production style. Compile again in the active project.")
        }
        guard shotId != "none" else {
            let dialect: VideoPromptDialectV1?
            if case .video = modality, let modelId {
                let modeID = inferredFreeVideoModeID(modelId)
                dialect = try PromptDialectRegistry.requireVideoDialect(
                    modelID: modelId,
                    modeID: modeID
                )
            } else {
                dialect = nil
            }
            return PromptBinding(
                projectKey: projectKey,
                shotId: "none",
                shotFingerprint: "none",
                styleFingerprint: styleFingerprint,
                compilerInputsSHA256: compilerInputsSHA256,
                promptDialectID: dialect?.id ?? "none",
                promptDialectVersion: dialect?.version ?? 0
            )
        }
        guard let root, try PipelineProductionPromptCompiler.workflow(editor: editor) != nil else {
            throw noProductionPlan(shotId)
        }
        return try await PipelineProductionPromptCompiler.binding(shotID: shotId, modality: modality, modelID: modelId,
            dataRoot: root, editor: editor, catalog: modelCatalog, projectKey: projectKey,
            styleFingerprint: styleFingerprint, compilerInputsSHA256: compilerInputsSHA256, frameRole: frameRole)
    }

    private static func noProductionPlan(_ shotID: String) -> ToolError {
        ToolError("This project has no production plan with shot '\(shotID)'. Pass a shot id from next_render_shot, or \"none\" if this prompt belongs to no shot.")
    }

    @MainActor
    static func currentFrameReferencePlan(
        editor: EditorViewModel?,
        shotId: String,
        modelId: String,
        modelCatalog: ModelCatalog = .shared,
        frameRole: String? = nil
    ) async throws -> FrameReferencePlanV1? {
        guard shotId != "none" else { return nil }
        guard let root = editor?.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { throw noProductionPlan(shotId) }
        return try await PipelineProductionPromptCompiler.framePlan(shotID: shotId, modelID: modelId,
            dataRoot: root, catalog: modelCatalog, frameRole: frameRole)
    }

    @MainActor
    private static func currentVideoContext(
        editor: EditorViewModel?,
        shotId: String,
        modelId: String,
        expectedBinding: PromptBinding,
        modelCatalog: ModelCatalog
    ) throws -> PromptComposer.VideoContext {
        guard shotId != "none" else {
            let modeID = inferredFreeVideoModeID(modelId)
            return PromptComposer.VideoContext(
                modeID: modeID,
                dialect: try PromptDialectRegistry.requireVideoDialect(
                    modelID: modelId,
                    modeID: modeID
                ),
                references: [],
                startState: "",
                endState: "",
                blocking: [],
                timedActionBeats: [],
                continuityLocks: [],
                transitionIntent: nil
            )
        }
        guard let root = editor?.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { throw noProductionPlan(shotId) }
        return try PipelineProductionPromptCompiler.videoContext(shotID: shotId, modelID: modelId,
            dataRoot: root, editor: editor, catalog: modelCatalog, binding: expectedBinding)
    }

    static func inferredFreeVideoModeID(_ modelId: String) -> String {
        let value = modelId.lowercased()
        if value.contains("reference-to-video") || value.contains("omni") { return "reference-to-video" }
        if value.contains("image-to-video") { return "image-to-video" }
        if value.contains("video-to-video") || value.contains("edit") { return "video-to-video" }
        if value.contains("extension") || value.contains("extend") { return "video-extension" }
        return "text-to-video"
    }

    @MainActor
    static func currentShotProjection(
        editor: EditorViewModel?,
        shotId: String
    ) throws -> PromptComposer.ShotProjection? {
        guard shotId != "none" else { return nil }
        guard let root = editor?.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              try PipelineProductionPromptCompiler.workflow(editor: editor) != nil else {
            throw noProductionPlan(shotId)
        }
        return try PipelineProductionPromptCompiler.shotProjection(shotID: shotId, dataRoot: root)
    }

    /// The gate itself, shared by every generate tool. `rawPrompt: true` is honored only when the
    /// pro toggle is on; otherwise the prompt must carry a valid compileToken for this model.
    @MainActor
    static func enforceGate(
        args: [String: Any],
        prompt: String,
        modelId: String,
        modality: PromptComposer.Modality,
        editor: EditorViewModel? = nil
    ) async throws {
        let shotId = args.string("shotId") ?? "none"
        if args.bool("rawPrompt") == true {
            guard rawPromptsAllowed else {
                throw ToolError(
                    "Raw prompts are disabled. Compile via compile_prompt(intent, model) and pass "
                    + "compiledPrompt + compileToken — or the user can enable \u{201C}Raw prompts (pro)\u{201D} "
                    + "in Settings \u{2192} Providers.")
            }
            guard shotId == "none" else {
                throw ToolError(
                    "Raw prompts cannot render a pipeline shot. Compile the current shot first."
                )
            }
            return
        }
        let remembered = args.string("compileToken").flatMap { rememberedBinding(token: $0, text: prompt, modelId: modelId) }
        let binding = try await currentBinding(
            editor: editor,
            shotId: shotId,
            modality: modality,
            modelId: modelId, frameRole: remembered?.frameRole
        )
        guard let token = args.string("compileToken"),
              let compiledBinding = rememberedBinding(
                  token: token,
                  text: prompt,
                  modelId: modelId
              ),
              binding.matchesCurrentState(of: compiledBinding) else {
            throw ToolError(
                "Uncompiled prompt. NGV never sends raw prompts to content models: call "
                + "compile_prompt(intent, model, shotId) first and pass its compiledPrompt, "
                + "compileToken, and shotId "
                + "here unchanged. If essential details are missing, ask the user BEFORE generating.")
        }
    }
}

extension PromptBinding {
    func withPromptIRSHA256(_ value: String) -> PromptBinding {
        var copy = self
        copy.promptIRSHA256 = value
        return copy
    }

    func withProjectionSHA256(_ value: String?) -> PromptBinding {
        var copy = self
        copy.projectionSHA256 = value
        return copy
    }

    func withRequestInputs(_ value: CompileRequestInputsV1?) -> PromptBinding {
        var copy = self
        copy.requestInputs = value
        return copy
    }

    /// The project state a compile was bound to: everything but the compile's own output identity
    /// (its IR and its projection) and what the request sends beside its prompt.
    func matchesCurrentState(of compiled: PromptBinding) -> Bool {
        withPromptIRSHA256("none").withProjectionSHA256(nil).withRequestInputs(nil)
            == compiled.withPromptIRSHA256("none").withProjectionSHA256(nil).withRequestInputs(nil)
    }

    func hasSameShotPlan(as other: PromptBinding) -> Bool {
        projectKey == other.projectKey
            && shotId == other.shotId
            && shotFingerprint == other.shotFingerprint
            && frameRole == other.frameRole
    }
}
