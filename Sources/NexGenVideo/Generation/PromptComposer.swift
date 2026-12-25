import Foundation
import NexGenEngine

/// Engine-backed prompt composition (concept §5: "the Prompt Generator composes from the Intent
/// Ledger"). This is the COMPILE half of the loop; `PromptCompiler` is only the gate (token mint +
/// enforcement). Free visual intent receives only film/look directives; shot-bound visual intent also
/// receives the exact referenced objects. The result runs the engine's pre-generation
/// `PromptLinter` — a lint ERROR blocks before money is spent; warnings pass as notes.
///
/// Video/image compose through the real engine builders (`PromptGenerator`); audio has no engine
/// builder (Seedance/image only), so it keeps the deterministic intent path without visual directives.
enum PromptComposer {
    private static let compositionPolicy = "approved-artifacts/v2"

    struct Composition: Sendable {
        let text: String
        let notes: [String]
        let sourceIRSHA256: String?
        let sourceIRData: Data?
        /// The knowledge projection a video prompt was compiled under; nil for other modalities.
        var projection: VideoPromptProjectionV1? = nil
    }

    struct VideoContext: Sendable {
        let modeID: String
        let dialect: VideoPromptDialectV1
        let references: [VideoPromptReferenceV1]
        let startState: String
        let endState: String
        let blocking: [String]
        let timedActionBeats: [TimedActionBeatV1]
        /// The approved plan's continuity locks, a model-owned axis from knowledge 3.6.0 on.
        let continuityLocks: [String]
        let transitionIntent: String?
        /// Pack policy lines (performance, lip sync, audio timing) that every revision states after the locks.
        var packDirectives: [String] = []
    }

    struct ImageContext: Sendable {
        let references: [FrameReferenceBindingV1]
        /// Sketch references carry identity, place and continuity; the look stays the project's own.
        var isSketch = false
    }

    static let sketchReferencePrefix = "Reference images: "

    static func sketchReferenceText(_ references: [FrameReferenceBindingV1]) -> String {
        guard !references.isEmpty else { return "" }
        let images = references.enumerated().map { "Image \($0.offset + 1): \($0.element.requirementIDs.first ?? $0.element.entityID)" }
        return sketchReferencePrefix + images.joined(separator: "; ") + "."
    }

    enum ComposeError: LocalizedError {
        case emptyIntent
        case lintBlocked(code: String, message: String)
        case tooLong(count: Int, cap: Int, modelId: String)

        var errorDescription: String? {
            switch self {
            case .emptyIntent:
                return "Empty intent — describe what to generate."
            case .lintBlocked(let code, let message):
                return "Prompt lint failed (\(code)): \(message)"
            case .tooLong(let count, let cap, let modelId):
                return "Compiled prompt is \(count) characters — \(modelId) accepts at most \(cap). Tighten the intent."
            }
        }
    }

    enum Modality: Sendable {
        case video, image, audio, music

        var usesVisualStyle: Bool {
            switch self {
            case .video, .image: true
            case .audio, .music: false
            }
        }
    }

    /// A shot's deterministic camera/framing projection plus the compliance read-surface, threaded into
    /// a per-shot compile so `PromptPayload.camera/composition` come from the SPEC (not reconstructed by
    /// the agent's intent) and the drift linter checks the built prompt against the shot. Port of the
    /// camera/composition projection in `frames/generate.py::_payload_from_shot` + the per-frame
    /// `lint_prompt_against_shot` call.
    struct ShotProjection: Sendable {
        let sourceMode: SourceMode
        let frameRole: String?
        let camera: String
        let cameraMovement: String
        let cameraMovementKind: CameraMovement?
        let cameraMovementDetail: String?
        let composition: String
        let videoSubject: String?
        let videoDirectives: [String]
        let imageDirectives: [String]
        let spec: ComplianceLinter.ShotSpec
        let ledgerReferences: LedgerDirectives.ShotRefs
        /// The deterministic cut-handle timing for this shot (#213), empty when it carries no handle.
        /// `forceHandles` is the project-wide override (brief.cut_handles_mode == with_overlap).
        let temporalStructure: String
        /// Legacy shot-list plan, kept to project its directives per knowledge revision.
        let legacyShot: Shot?

        /// The plan directives this shot's video prompt states under `projection`. Legacy returns
        /// exactly `videoDirectives`; V2 plans carry locks and cues through the video context.
        func videoDirectives(projection: VideoPromptProjectionV1) -> [String] {
            guard projection.appliesEconomy, let legacyShot, let plan = legacyShot.productionPlan else {
                return videoDirectives
            }
            return plan.providerDirectives(projection: projection) + legacyShot.productionBlockingDirectives
        }

        init(_ shot: Shot, forceHandles: Bool = false) {
            let productionPlan = shot.productionPlan
            sourceMode = shot.sourceMode
            frameRole = nil
            camera = shot.cameraSetup?.promptProse() ?? ""
            cameraMovement = productionPlan?.cameraMovement.promptProse(
                detail: productionPlan?.cameraMovementDetail
            ) ?? ""
            cameraMovementKind = productionPlan?.cameraMovement
            cameraMovementDetail = productionPlan?.cameraMovementDetail
            composition = shot.framing?.compositionProse ?? ""
            videoSubject = productionPlan?.primaryAction
            videoDirectives = (productionPlan?.providerDirectives ?? [])
                + shot.productionBlockingDirectives
            imageDirectives = (productionPlan?.stillProviderDirectives ?? [])
                + shot.productionBlockingDirectives
            ledgerReferences = LedgerDirectives.ShotRefs(
                id: shot.id,
                characterRefs: shot.characterRefs,
                locationRef: shot.locationRef,
                propRefs: shot.propRefs
            )
            spec = ComplianceLinter.ShotSpec(
                framing: shot.framing?.rawValue,
                cameraHeight: shot.cameraSetup?.height.rawValue,
                blockingGazes: shot.characterBlocking.map(\.gaze),
                notes: shot.notes ?? "")
            temporalStructure = CutHandles.temporalStructure(for: shot, forceAll: forceHandles) ?? ""
            legacyShot = shot
        }
        init(execution: ExecutionShotV1, intent: ShotPlanningDraftV1.ShotIntent, bible: Bible,
             entityIDs: [String] = [], boundaryRole: String? = nil, visualDirectives: [String] = [],
             endBoundary: ProductionFrameBoundaryV1? = nil, cutHandles: PipelineProductionCutHandles.Planned? = nil) {
            switch execution.sourceMode {
            case .generated: sourceMode = .generated
            case .imported: sourceMode = .imported
            case .aiEnhanced: sourceMode = .aiEnhanced
            }
            frameRole = boundaryRole
            let boundary = boundaryRole == "end" ? endBoundary : nil
            let endCamera = execution.camera.endpoint
                ?? (execution.camera.movementID == CameraMovement.static.rawValue ? execution.camera.placement : nil)
            let boundaryCamera = boundaryRole == "end" ? endCamera : execution.camera.placement
            camera = [boundaryCamera, boundary?.cameraAngle ?? intent.camera.framing.cameraView, boundary?.cameraHeight]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "; ")
            cameraMovement = intent.camera.movement.promptProse(detail: intent.camera.movementDetail)
            cameraMovementKind = intent.camera.movement
            cameraMovementDetail = intent.camera.movementDetail
            composition = boundary.map { $0.visibleZones.joined(separator: ", ") } ?? intent.camera.framing.composition
            videoSubject = execution.primaryAction
            videoDirectives = intent.camera.blocking + visualDirectives
            imageDirectives = intent.camera.blocking + visualDirectives + (boundary?.promptConstraints ?? [])
            var characters: [String] = []
            var locations: [String] = []
            var props: [String] = []
            for id in Set(entityIDs + execution.blocking.map(\.entityID)).sorted() {
                switch bible.lookupId(id) {
                case .character, .ensemble: characters.append(id)
                case .location: locations.append(id)
                case .prop: props.append(id)
                case nil: break
                }
            }
            ledgerReferences = .init(id: execution.id, characterRefs: characters, locationRef: locations.first, propRefs: props)
            spec = .init(framing: boundary?.framing ?? intent.camera.framing.scale, cameraHeight: boundary?.cameraHeight,
                blockingGazes: boundary.map { $0.gaze.isEmpty ? [] : [$0.gaze] } ?? [], notes: boundary?.cameraAngle ?? intent.camera.framing.cameraView)
            temporalStructure = cutHandles.flatMap { CutHandles.temporalStructure(pre: $0.pre, post: $0.post) } ?? ""
            legacyShot = nil
        }
    }

    /// Compose one model-ready prompt from free intent + the project ledger, running the engine
    /// linter as the pre-generation gate. `projectDir` is the open project's URL (see
    /// `EditorViewModel.workingRoot`); when it isn't a project yet, composition proceeds with an
    /// empty ledger. When `shot` is set (a per-shot render/frame compile), the shot's structured
    /// camera + framing are projected into the payload and the compliance drift linter runs on the
    /// built prompt, its findings surfaced as notes (warn-level, non-blocking — as in Python).
    static func compose(
        intent: String,
        modality: Modality,
        modelId: String,
        aspectRatio: String = "",
        durationSeconds: Double? = nil,
        projectDir: URL?,
        setting: String = "",
        lighting: String = "",
        style: String = "",
        medium: String = "",
        shot: ShotProjection? = nil,
        preserveComposition: Bool = false,
        videoContext: VideoContext? = nil,
        imageContext: ImageContext? = nil,
        capturesImageIR: Bool = false,
        steering: [PromptSteeringV1] = [],
        techniqueCandidate: ProductionTechniqueV1? = nil
    ) async throws -> Composition {
        let trimmed = normalize(intent)
        guard !trimmed.isEmpty else { throw ComposeError.emptyIntent }
        if techniqueCandidate != nil {
            guard case .video = modality else {
                throw ComposeError.lintBlocked(code: "TECHNIQUE_CANDIDATE_WITHOUT_VIDEO",
                    message: "A technique candidate compiles only a video prompt.")
            }
        }
        if !steering.isEmpty {
            guard case .video = modality else {
                throw ComposeError.lintBlocked(code: "STEERING_WITHOUT_PLANNED_VIDEO",
                    message: "Steering applies only to a video prompt.")
            }
            if shot != nil {
                guard steering.allSatisfy({ $0.camera == nil }) else {
                    throw ComposeError.lintBlocked(code: "STEERING_CAMERA_FROM_PLAN",
                        message: "A planned shot takes its camera verbatim from the plan; a steering entry names only the axis, reason and basis.")
                }
            } else {
                // A free compile has no plan: only the camera axis can be steered, and the entry
                // carries the camera line itself.
                guard steering.allSatisfy({ $0.axis == .camera && $0.camera != nil }) else {
                    throw ComposeError.lintBlocked(code: "STEERING_WITHOUT_PLANNED_VIDEO",
                        message: "Without a planned shot only the camera can be steered: one entry {axis: camera, reason, basis, camera: \"the camera line\"}. Other axes apply only to a planned video shot.")
                }
            }
        }

        // #223: a composition-preserving pass (video-to-video restyle) is the OPPOSITE of a generation
        // — it must invent nothing. Refuse an intent that asks it to before any money is spent; the
        // model would otherwise either ignore the ask or silently break the one guarantee it makes.
        if preserveComposition, let violation = RestylePrompt.lintIntent(trimmed).first {
            throw ComposeError.lintBlocked(code: violation.code, message: violation.message)
        }

        var directives = await lockedProjectDirectives(
            projectDir: projectDir,
            modality: modality,
            shot: shot
        )
        // The preservation clause is COMPOSED IN, not asked for: it rides as a directive so it survives
        // into the built prompt deterministically, exactly like a locked ledger directive.
        if preserveComposition {
            directives = ProjectDirectives(
                all: directives.all + [RestylePrompt.preservationClause],
                locked: directives.locked + [RestylePrompt.preservationClause])
        }

        let composed: String
        var sourceIRSHA256: String?
        var sourceIRData: Data?
        var notes: [String] = []
        var videoProjection: VideoPromptProjectionV1?
        let productionStyle = try projectDir.flatMap { project -> ResolvedProductionStyleV1? in
            guard modality.usesVisualStyle else { return nil }
            guard let root = DataRootResolver.dataRoot(of: project) else { return nil }
            let style = try ProductionStyleStoreV1.load(dataRoot: root)
            if style != nil {
                let gates = try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile)
                let isDesignStill: Bool
                if case .image = modality { isDesignStill = shot == nil } else { isDesignStill = false }
                guard gates.gates["production_design"]?.approved == true || isDesignStill else {
                    throw ComposeError.lintBlocked(code: "STYLE_NOT_APPROVED", message: "Approve Production Design before using its style for production shots.")
                }
                if gates.gates["production_design"]?.approved != true {
                    notes.append("Production Design style proposal; this still does not approve the style.")
                }
            }
            return style
        }
        switch modality {
        case .video:
            let revision = try knowledgeRevision(projectDir: projectDir)
            let videoContext = try videoContext ?? freeVideoContext(modelId: modelId, revision: revision)
            let technique = try projectionTechnique(projectDir: projectDir, candidate: techniqueCandidate)
            let projection = try VideoPromptProjectionV1(
                revision: revision, steering: steering, technique: technique,
                cameraDuty: VideoPromptCameraDutyV1.requiresCameraLine(dialect: videoContext.dialect),
                techniqueCandidate: techniqueCandidate != nil)
            videoProjection = projection
            let filmLight = try lightingFragment(projectDir: projectDir, revision: projection.revision)
            let projectsCamera = projection.projects(.camera)
            // Veo states its one camera line in every 3.6.0 prompt: the approved setup and movement,
            // together in the camera line so the movement appears exactly once.
            let cameraLineCarriesMovement = projection.appliesEconomy && projection.cameraDuty
            let continuityLocks = (projection.projects(.continuityLocks) ? videoContext.continuityLocks : [])
                + videoContext.packDirectives
            let acceptsFreeContext = shot == nil
            var payload = PromptPayload(
                subject: shot?.videoSubject ?? trimmed,
                setting: acceptsFreeContext ? normalize(setting) : "",
                style: acceptsFreeContext ? normalize(style) : "",
                light: acceptsFreeContext ? normalize(lighting) : "",
                durationS: durationSeconds,
                aspectRatio: aspectRatio,
                directives: directives.all + (shot?.videoDirectives(projection: projection) ?? [])
                    + [projectsCamera && !cameraLineCarriesMovement ? shot?.cameraMovement ?? "" : ""]
                        .filter { !$0.isEmpty }
            )
            if let shot {
                payload.camera = !projectsCamera ? ""
                    : cameraLineCarriesMovement
                        ? [shot.camera, shot.cameraMovement].filter { !$0.isEmpty }.joined(separator: ", ")
                        : shot.camera
                payload.composition = shot.composition
                payload.temporalStructure = shot.temporalStructure
            }
            if let filmLight {
                // Renderability §5b (3.6.0): the film has one lighting fragment, written once in the bible and
                // pasted verbatim into every prompt; a free request may repeat it but never rephrase it.
                guard payload.light.isEmpty || payload.light == filmLight else {
                    throw ComposeError.lintBlocked(code: "LIGHTING_FRAGMENT_CONFLICT",
                        message: "The requested lighting differs from the film's lighting fragment in the Bible. Every prompt "
                            + "carries that fragment verbatim; change the Bible's lighting text to change the film's light.")
                }
                payload.light = ""
            }
            try apply(productionStyle, to: &payload, plannedCamera: shot != nil, still: false)
            if let filmLight { payload.light = filmLight }
            if acceptsFreeContext { applyMedium(medium, to: &payload) }
            // A free compile states the camera only from its recorded camera steering entry.
            if shot == nil, let steered = projection.steering.first(where: { $0.axis == .camera })?.camera {
                let steeredCamera = normalize(steered)
                guard payload.camera.isEmpty || normalize(payload.camera) == steeredCamera else {
                    throw ComposeError.lintBlocked(code: "PROJECT_STYLE_CONFLICT",
                        message: "The steered camera conflicts with the camera of Production Design. Explicitly revise and approve that decision before compiling a different camera.")
                }
                payload.camera = steeredCamera
            }
            if cameraLineCarriesMovement,
               payload.camera.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let message = shot != nil
                    ? "Veo writes its one camera line in every prompt, and this shot has no approved camera. Approve the shot's camera before compiling for Veo; none is invented."
                    : "Veo writes its one camera line in every prompt, and this prompt has no planned shot to take it from. Pass the camera as one steering entry {axis: camera, reason, basis, camera: \"the camera line\"}; none is invented."
                throw ComposeError.lintBlocked(code: "VEO_CAMERA_NOT_APPROVED", message: message)
            }
            try rejectDirectiveContradictions(payload, additional: videoContext.blocking + continuityLocks)
            let ir = VideoPromptIRV1(
                payload: payload,
                modeID: videoContext.modeID,
                references: videoContext.references,
                startState: videoContext.startState,
                endState: videoContext.endState,
                blocking: videoContext.blocking,
                timedActionBeats: videoContext.timedActionBeats,
                continuityLocks: continuityLocks,
                transitionIntent: videoContext.transitionIntent
            )
            let irBytes = try VideoPromptCanonicalCodecV1.encode(ir)
            sourceIRData = irBytes
            sourceIRSHA256 = FileDigest.sha256(of: irBytes)
            composed = try PromptGenerator.buildVideoPrompt(
                ir: ir,
                dialect: videoContext.dialect,
                projection: projection
            )
            if let filmLight, !ProductionLightingFragmentV1.shotsMissingVerbatimFragment(
                fragment: filmLight, promptsByShotID: [ir.modeID: composed], revision: projection.revision
            ).isEmpty {
                throw ComposeError.lintBlocked(code: "LIGHTING_FRAGMENT_NOT_VERBATIM",
                    message: "The film's lighting fragment does not reach the compiled prompt word for word: the compiler "
                        + "removes vague praise such as \"cinematic\", rewrites lens numbers such as \"35mm\" and turns "
                        + "\"no ...\" phrases positive. Rewrite the Bible's lighting text in plain light-direction words; "
                        + "it is pasted unchanged into every prompt.")
            }
            if let shot,
               let violation = ProductionPromptPolicy.videoPromptViolations(
                   composed,
                   expectedMovement: shot.cameraMovementKind,
                   expectedMovementDetail: shot.cameraMovementDetail,
                   revision: projection.revision,
                   projectsCamera: projectsCamera
               ).first {
                throw ComposeError.lintBlocked(code: "PRODUCTION_PLAN_CAMERA_CONFLICT", message: violation)
            }
            notes.append(contentsOf: try lint(composed, lockedDirectives: directives.locked))
        case .image:
            let acceptsFreeContext = shot == nil
            var payload = PromptPayload(
                subject: trimmed,
                setting: acceptsFreeContext ? normalize(setting) : "",
                style: acceptsFreeContext ? normalize(style) : "",
                light: acceptsFreeContext ? normalize(lighting) : "",
                aspectRatio: aspectRatio,
                multiRefHints: imageContext.map {
                    $0.isSketch ? [] : frameReferenceHints($0.references)
                } ?? [],
                directives: directives.all + (shot?.imageDirectives ?? [])
            )
            if let imageContext, imageContext.isSketch, !imageContext.references.isEmpty {
                payload.directives.append(sketchReferenceText(imageContext.references))
            }
            if let shot {
                payload.camera = shot.camera
                payload.composition = shot.composition
                if let role = shot.frameRole { payload.isStartFrame = role == "start" }
            }
            try apply(productionStyle, to: &payload, plannedCamera: shot != nil, still: true)
            if acceptsFreeContext { applyMedium(medium, to: &payload) }
            try rejectDirectiveContradictions(payload)
            if capturesImageIR {
                sourceIRData = try ProductionCompiledPromptStore.imageIR(payload: payload)
                sourceIRSHA256 = sourceIRData.map { FileDigest.sha256(of: $0) }
            } else { sourceIRSHA256 = nil }
            composed = try PromptGenerator.buildImagePrompt(modelID: engineModelID(modelId), payload: payload)
            if shot != nil,
               let violation = ProductionPromptPolicy.stillPromptViolations(composed).first {
                throw ComposeError.lintBlocked(code: "STILL_PROMPT_CAMERA_MOTION", message: violation)
            }
            notes.append(contentsOf: PromptDialectRegistry.imageDialectNotes(
                modelID: modelId, revision: try knowledgeRevision(projectDir: projectDir)))
            notes.append(contentsOf: try lint(composed, lockedDirectives: directives.locked))
        case .audio, .music:
            sourceIRSHA256 = nil
            // The ledger has no audio-typed directives, so audio keeps the caller's compiled intent.
            composed = composeAudio(intent: trimmed, directives: directives)
            let mergedCount = directives.locked.filter { !trimmed.localizedCaseInsensitiveContains($0) }.count
            if mergedCount > 0 {
                notes.append("merged \(mergedCount) locked ledger directive(s)")
            }
            try lintAudio(composed, lockedDirectives: directives.locked)
        }

        // Compliance drift: does the built prompt still match the shot's declared camera / framing /
        // gaze / setting? Warn-level, non-blocking — the safety net Python runs on every frame build.
        if let shot {
            for f in ComplianceLinter.lintPromptAgainstShot(composed, shot.spec) {
                notes.append("\(f.code): \(f.message)")
            }
        }

        let cap = PromptCompiler.lengthCap(modelId: modelId)
        guard composed.count <= cap else {
            throw ComposeError.tooLong(count: composed.count, cap: cap, modelId: modelId)
        }
        return Composition(
            text: composed,
            notes: notes,
            sourceIRSHA256: sourceIRSHA256,
            sourceIRData: sourceIRData,
            projection: videoProjection
        )
    }

    /// The film's lighting fragment a 3.6.0 video prompt carries verbatim (renderability §5b): the Bible
    /// look guide's lighting text with whitespace runs collapsed. It replaces any other lighting text in the
    /// prompt's light block. Nil for 3.1.1 projects, without a project or Bible, or without a lighting text.
    static func lightingFragment(projectDir: URL?, revision: ProductionKnowledgeRevisionV1) throws -> String? {
        guard ProductionReferencePlanningRevisionV1.applies(revision), let projectDir,
              let root = DataRootResolver.dataRoot(of: projectDir),
              let bible = try loadBible(dataRoot: root),
              let fragment = ProductionLightingFragmentV1.fragment(bible: bible) else { return nil }
        let value = normalize(fragment)
        return value.isEmpty ? nil : value
    }

    /// The production knowledge revision of the open project: its pin, or legacy without a project.
    static func knowledgeRevision(projectDir: URL?) throws -> ProductionKnowledgeRevisionV1 {
        guard let projectDir, let root = DataRootResolver.dataRoot(of: projectDir) else { return .legacy }
        return try ProductionKnowledgePinStoreV1.revision(dataRoot: root)
    }

    /// The recorded prompting technique a video prompt is compiled in: nil for a legacy project or
    /// without a project; a 3.6.0 project that has not decided its technique cannot compile one.
    static func promptTechnique(projectDir: URL?) throws -> ProductionTechniqueV1? {
        guard let projectDir, let root = DataRootResolver.dataRoot(of: projectDir) else { return nil }
        return try ProductionTechniqueStoreV1.requireForCompile(dataRoot: root)
    }

    /// Only a legacy answer explicitly requested a candidate comparison.
    static func projectionTechnique(
        projectDir: URL?,
        candidate: ProductionTechniqueV1?
    ) throws -> ProductionTechniqueV1? {
        let recorded = try promptTechnique(projectDir: projectDir)
        guard let candidate else { return recorded }
        guard let projectDir, let root = DataRootResolver.dataRoot(of: projectDir),
              let current = try ProductionTechniqueStoreV1.load(dataRoot: root)?.current,
              current.status == .assumed, current.answer != nil else {
            throw ComposeError.lintBlocked(code: "TECHNIQUE_CANDIDATE_NOT_ASSUMED",
                message: "Candidate comparisons require an existing director test request. Omit techniqueCandidate to compile with the recorded technique.")
        }
        return candidate
    }

    static func frameReferenceHints(
        _ references: [FrameReferenceBindingV1]
    ) -> [String] {
        references.map { reference in
            let role = PipelineFrameContinuity.roles(of: reference).joined(separator: " and ")
            let identity = reference.entityID.isEmpty
                ? role
                : "<\(reference.entityID)>"
            let view = reference.viewID.isEmpty
                ? ""
                : ", view \(reference.viewID)"
            let purpose = reference.purpose.isEmpty
                ? ""
                : "; \(reference.purpose)"
            return "defines \(role) \(identity)\(view)\(purpose)"
        }
    }

    // A host-owned rendering medium, such as a rough Storyboard sketch, renders the approved look instead of replacing it.
    private static func applyMedium(_ medium: String, to payload: inout PromptPayload) {
        let medium = normalize(medium)
        guard !medium.isEmpty else { return }
        guard !payload.style.isEmpty else { payload.style = medium; return }
        payload.style = (medium.last.map { ".!?".contains($0) } == true ? medium : medium + ".") + " " + payload.style
    }

    private static func apply(_ style: ResolvedProductionStyleV1?, to payload: inout PromptPayload,
                              plannedCamera: Bool, still: Bool) throws {
        guard let style else { return }
        let resolvedStyle = [style.value(.character), style.value(.color)].compactMap { $0 }.joined(separator: " ")
        if !plannedCamera {
            for (requested, resolved, dimension) in [(payload.style, resolvedStyle, "style"), (payload.light, style.value(.lighting) ?? "", "lighting")] {
                guard requested.isEmpty || resolved.isEmpty || normalize(requested) == normalize(resolved) else {
                    throw ComposeError.lintBlocked(code: "PROJECT_STYLE_CONFLICT",
                        message: "The requested " + dimension + " conflicts with Production Design. Explicitly revise and approve that decision before compiling a different look.")
                }
            }
        }
        if !resolvedStyle.isEmpty { payload.style = resolvedStyle }
        if let light = style.value(.lighting) { payload.light = light }
        if !plannedCamera, let composition = style.value(.composition) { payload.composition = composition }
        if !plannedCamera, !still,
           let camera = style.selection.overrides.first(where: { $0.dimension == .camera })?.value {
            payload.camera = camera
        }
    }

    // MARK: - Ledger

    private struct ProjectDirectives: Sendable {
        let all: [String]
        let locked: [String]
    }

    private static func lockedProjectDirectives(
        projectDir: URL?,
        modality: Modality,
        shot: ShotProjection?
    ) async -> ProjectDirectives {
        guard modality.usesVisualStyle,
              let projectDir,
              let root = DataRootResolver.dataRoot(of: projectDir) else {
            return ProjectDirectives(all: [], locked: [])
        }
        let references = shot?.ledgerReferences ?? LedgerDirectives.ShotRefs(
            id: nil,
            characterRefs: [],
            locationRef: nil,
            propRefs: []
        )
        return await Task.detached {
            loadDirectives(dataRoot: root, references: references)
        }.value
    }

    static func inputFingerprint(projectDir: URL?) async throws -> String {
        guard let projectDir, let root = DataRootResolver.dataRoot(of: projectDir) else {
            return FileDigest.sha256(of: Data(compositionPolicy.utf8))
        }
        return try await Task.detached(priority: .utility) {
            struct Inputs: Encodable {
                let compositionPolicy: String
                let artifactHashes: [String: String]
                let directives: [String]
                let locked: [String]
            }
            var hashes: [String: String] = [:]
            for path in [PipelineLayout.ledgerFile, PipelineLayout.briefFile] {
                if FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) {
                    hashes[path] = try FileDigest.sha256(of: ProjectLocalFile.resolve(path, dataRoot: root))
                } else { hashes[path] = "absent" }
            }
            if let technique = try ProductionTechniqueStoreV1.compilerFingerprint(dataRoot: root) {
                hashes[ProductionTechniqueStateV1.filename] = technique
            }
            // 3.6.0 only: a changed lighting fragment changes every video prompt, so it stales the compile.
            if let fragment = try lightingFragment(projectDir: projectDir,
                                                   revision: ProductionKnowledgePinStoreV1.revision(dataRoot: root)) {
                hashes[PipelineLayout.bibleFile + "#look.lighting"] = FileDigest.sha256(of: Data(fragment.utf8))
            }
            let values = loadDirectives(
                dataRoot: root,
                references: LedgerDirectives.ShotRefs(
                    id: nil,
                    characterRefs: [],
                    locationRef: nil,
                    propRefs: []
                )
            )
            return FileDigest.sha256(of: try GenerationPackageV1.canonicalData(Inputs(compositionPolicy: compositionPolicy, artifactHashes: hashes,
                directives: values.all, locked: values.locked)))
        }.value
    }

    private static func loadDirectives(
        dataRoot root: URL,
        references: LedgerDirectives.ShotRefs
    ) -> ProjectDirectives {
        let store = YAMLArtifactStore(dataRoot: root)
        var all: [String] = []
        var locked: [String] = []
        var seen = Set<String>()
        func add(_ raw: String, locked isLocked: Bool) {
            let directive = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !directive.isEmpty, !seen.contains(directive.lowercased()) else { return }
            seen.insert(directive.lowercased())
            all.append(directive)
            if isLocked { locked.append(directive) }
        }
        if let ledger = try? store.load(Ledger.self, at: PipelineLayout.ledgerFile) {
            let selected = LedgerDirectives.directivesForShot(
                ledger: ledger,
                shot: references
            )
            let lockedSet = Set(selected.locked.map { $0.lowercased() })
            for directive in selected.directives {
                add(directive, locked: lockedSet.contains(directive.lowercased()))
            }
        }
        return ProjectDirectives(all: all, locked: locked)
    }

    private static func rejectDirectiveContradictions(_ payload: PromptPayload, additional: [String] = []) throws {
        let statements = [payload.subject, payload.setting, payload.style, payload.light,
                          payload.composition, payload.camera] + payload.directives + additional
        if let conflict = PromptDirectiveConflict.first(in: statements, negatives: payload.negatives) {
            throw ComposeError.lintBlocked(code: "CONTRADICTORY_DIRECTIVES",
                message: "The prompt both requires and excludes ‘\(conflict)’. Resolve the conflicting intent, ledger or approved artifact before compiling.")
        }
    }

    // MARK: - Audio composition (no engine builder)

    private static func composeAudio(intent: String, directives: ProjectDirectives) -> String {
        var text = intent
        let missing = directives.locked.filter { !text.localizedCaseInsensitiveContains($0) }
        if !missing.isEmpty {
            let suffix = text.hasSuffix(".") ? " " : ". "
            text += suffix + missing.joined(separator: ". ")
        }
        return text
    }

    // MARK: - Linting

    /// Run the engine linter over a composed video/image prompt. Returns warning/info notes; a lint
    /// ERROR throws so the controller blocks before the render. Locked-directive survival is checked
    /// with the compliance linter (a lock is a promise — its absence is an ERROR).
    private static func lint(_ prompt: String, lockedDirectives: [String]) throws -> [String] {
        var findings = PromptLinter.lintPrompt(prompt)
        // Compliance: every locked directive must have survived into the final prompt.
        for f in ComplianceLinter.lintLockedDirectives(prompt, lockedDirectives: lockedDirectives) {
            findings.append(PromptLinter.LintFinding(
                severity: f.severity == "error" ? .error : .warn, code: f.code, message: f.message))
        }
        if let blocking = findings.first(where: { $0.severity == .error }) {
            throw ComposeError.lintBlocked(code: blocking.code, message: blocking.message)
        }
        return findings.filter { $0.severity != .error }.map { "\($0.code): \($0.message)" }
    }

    /// Audio has no builder-normalized prompt, so the full slop/format checks would over-fire on plain
    /// speech/music intent. Only the check that matters for a merged text prompt runs: a locked
    /// directive dropping out (ERROR).
    private static func lintAudio(_ prompt: String, lockedDirectives: [String]) throws {
        for f in ComplianceLinter.lintLockedDirectives(prompt, lockedDirectives: lockedDirectives)
        where f.severity == "error" {
            throw ComposeError.lintBlocked(code: f.code, message: f.message)
        }
    }

    // MARK: - Helpers

    static func normalize(_ intent: String) -> String {
        intent
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The engine builders split the model id on the first `:` to pick a provider. App model ids use
    /// `provider/model` (e.g. `runway/gen4.5`, `fal-ai/veo3`); normalize the first `/` to `:` so the
    /// builder's provider dispatch matches.
    static func engineModelID(_ modelId: String) -> String {
        guard let slash = modelId.firstIndex(of: "/") else { return modelId }
        return modelId.replacingCharacters(in: slash...slash, with: ":")
    }

    private static func freeVideoContext(
        modelId: String,
        revision: ProductionKnowledgeRevisionV1
    ) throws -> VideoContext {
        let modeID = PromptCompiler.inferredFreeVideoModeID(modelId)
        return VideoContext(
            modeID: modeID,
            dialect: try PromptDialectRegistry.requireVideoDialect(
                modelID: modelId,
                modeID: modeID,
                revision: revision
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
}
