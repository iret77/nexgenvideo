import Foundation
import Testing
import NexGenEngine
@testable import NexGenVideo

/// PromptComposer per-shot compile: deterministic camera/framing projection + compliance drift linter
/// on the running compile path (#197). Ports the camera/composition projection of
/// `frames/generate.py::_payload_from_shot` + the per-frame `lint_prompt_against_shot` call.
@Suite("prompt compose: shot projection + drift (#197)")
@MainActor
struct PromptComposerShotTests {
    /// One planned shot as the composer receives it.
    static func projection(
        action: String = "the performer waits", movement: CameraMovement = .static, movementDetail: String? = nil,
        scale: String = "full", composition: String = "full framing", cameraView: String = "eye level, frontal",
        sourceMode: ExecutionSourceModeV1 = .generated, blocking: [String] = [], bible: Bible? = nil, entityIDs: [String] = [],
        id: String = "shot-00000000-0000-0000-0000-000000000001"
    ) throws -> PromptComposer.ShotProjection {
        PromptComposer.ShotProjection(
            execution: .init(id: id, sourceMode: sourceMode, startState: .init(summary: "The performer stands ready"),
                endState: .init(summary: "The performer rests"), primaryAction: action,
                camera: .init(movementID: movement.rawValue, placement: "tripod at the stage edge"), renderability: .green),
            intent: .init(shotID: id, sourceMode: .generated,
                camera: .init(framing: .init(scale: scale, composition: composition, cameraView: cameraView),
                    movement: movement, movementDetail: movementDetail, blocking: blocking), obligations: []),
            bible: try bible ?? Bible(project: "prompt-test", generated: "2026-09-09", generator: "test"),
            entityIDs: entityIDs)
    }

    static func project(ledger: Ledger, brief: Brief? = nil) throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("prompt-compiler-\(UUID().uuidString)", isDirectory: true)
        let dataRoot = try ProjectScaffold.initProject(
            home: home,
            name: "prompt-test",
            mode: .section
        )
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        try store.save(ledger, to: PipelineLayout.ledgerFile)
        if let brief {
            try store.save(brief, to: PipelineLayout.briefFile)
        }
        try Fixtures.prepareProjectPackage(at: home)
        return home
    }

    static func removeProject(_ project: URL, editor: EditorViewModel) {
        editor.releaseWorkingCopy()
        if let key = ProjectIdentity.existingKey(for: project) {
            ProjectWorkingCopy.discard(key: key)
        }
        try? FileManager.default.removeItem(at: project)
    }

    @Test("the steered shot camera and the framing are projected into the compiled prompt from the spec")
    func projectsCamera() async throws {
        let shot = try Self.projection(scale: "wide", composition: "wide framing", cameraView: "high angle")
        let c = try await PromptComposer.compose(
            intent: "a lone figure stands at the edge of a rooftop overlooking the city",
            modality: .video, modelId: "fal/seedance-2.0", projectDir: nil,
            shot: shot,
            steering: [PromptSteeringV1(axis: .camera, reason: .deliberateLook, basis: "The high angle isolates the figure.")])
        #expect(c.text.contains("high angle"))
        #expect(c.text.contains("wide framing"))
    }

    @Test("drift linter fires in compose when the prompt contradicts the shot's framing")
    func driftFires() async throws {
        let c = try await PromptComposer.compose(
            intent: "a close-up of a lone figure on a rooftop",
            modality: .image, modelId: "openai/gpt-image-2", projectDir: nil,
            shot: try Self.projection(scale: "wide", composition: "wide framing"))
        #expect(c.notes.contains { $0.contains("FRAMING_MISMATCH") })
    }

    @Test("without a shot, no drift note is raised")
    func noShotNoProjection() async throws {
        let c = try await PromptComposer.compose(
            intent: "a close-up of a lone figure on a rooftop",
            modality: .image, modelId: "openai/gpt-image-2", projectDir: nil)
        #expect(!c.notes.contains { $0.contains("FRAMING_MISMATCH") })
    }

    @Test("production plan projects motion only into video and blocking into both modalities")
    func projectsProductionPlan() async throws {
        let detail = "35mm follow from full shot to medium close-up"
        let projection = try Self.projection(action: "the performer raises one hand", movement: .dollyIn,
            movementDetail: detail, blocking: ["performer: left third, beside the hall doorway"])
        let video = try await PromptComposer.compose(
            intent: "the performer runs away while the camera pans right",
            modality: .video, modelId: "fal/seedance-2.0", projectDir: nil,
            setting: "inside the red rehearsal room",
            lighting: "soft window light from camera left",
            style: "restrained hand-drawn animation",
            shot: projection,
            steering: [PromptSteeringV1(axis: .camera, reason: .canon, basis: "The fixture's plan states it.")]
        )
        let image = try await PromptComposer.compose(
            intent: "the performer holds the marked t=0 pose",
            modality: .image, modelId: "openai/gpt-image-2", projectDir: nil,
            setting: "caller supplied rehearsal room",
            lighting: "caller supplied window light",
            style: "caller supplied oil paint",
            shot: projection
        )

        #expect(video.text.contains("the performer raises one hand"))
        #expect(!image.text.contains("the performer raises one hand"))
        #expect(video.text.contains("beside the hall doorway"))
        #expect(image.text.contains("beside the hall doorway"))
        #expect(video.text.contains("single controlled dolly-in"))
        #expect(!video.text.contains("runs away"))
        #expect(!video.text.contains("pans right"))
        #expect(!video.text.contains("inside the red rehearsal room"))
        #expect(!video.text.contains("soft window light from camera left"))
        #expect(!video.text.contains("restrained hand-drawn animation"))
        #expect(!image.text.contains("single controlled dolly-in"))
        #expect(!image.text.contains("35mm follow"))
        #expect(!image.text.contains("caller supplied rehearsal room"))
        #expect(!image.text.contains("caller supplied window light"))
        #expect(!image.text.contains("caller supplied oil paint"))
        #expect(ProductionPromptPolicy.videoPromptViolations(
            video.text,
            expectedMovement: .dollyIn,
            expectedMovementDetail: detail
        ).isEmpty)
        #expect(ProductionPromptPolicy.stillPromptViolations(image.text).isEmpty)
    }

    @Test("planned still compilation blocks synonym camera motion in caller intent")
    func blocksStillCameraMotion() async throws {
        let shot = try Self.projection(action: "the performer raises one hand", movement: .dollyIn)

        await #expect(throws: PromptComposer.ComposeError.self) {
            try await PromptComposer.compose(
                intent: "the performer holds still while the view glides forward",
                modality: .image,
                modelId: "openai/gpt-image-2",
                projectDir: nil,
                shot: shot
            )
        }
    }

    @Test("camera-motion synonyms are rejected independently of exact plan prose")
    func rejectsCameraMotionSynonyms() {
        #expect(!ProductionPromptPolicy.stillPromptViolations("Static subject, pan left").isEmpty)
        #expect(!ProductionPromptPolicy.stillPromptViolations("Static subject, tilt up").isEmpty)
        #expect(!ProductionPromptPolicy.stillPromptViolations("Static subject, zoom in").isEmpty)
        #expect(!ProductionPromptPolicy.stillPromptViolations(
            "Static subject while the camera glides forward"
        ).isEmpty)
        for prompt in [
            "Static subject while the camera dollies forward",
            "Static subject while the camera dollies backward",
            "Static subject while the camera is dollying",
            "Static subject while the camera drifts forward",
            "Static subject while the camera creeps in",
            "Static subject while the camera eases back",
            "Static subject while the camera floats past",
            "Static subject while the camera crawls closer",
            "Static subject while the camera swoops down",
            "Static subject while the frame rises",
            "Static subject while the view descends",
        ] {
            #expect(!ProductionPromptPolicy.stillPromptViolations(prompt).isEmpty)
        }
        #expect(!ProductionPromptPolicy.videoPromptViolations(
            "Locked-off static camera. The camera dollies forward.",
            expectedMovement: .static,
            expectedMovementDetail: nil
        ).isEmpty)
        #expect(!ProductionPromptPolicy.videoPromptViolations(
            "Single controlled dolly-in. The view pans right.",
            expectedMovement: .dollyIn,
            expectedMovementDetail: nil
        ).isEmpty)
        #expect(!ProductionPromptPolicy.videoPromptViolations(
            "Single controlled pan. The camera pans right.",
            expectedMovement: .pan,
            expectedMovementDetail: nil
        ).isEmpty)
        #expect(!ProductionPromptPolicy.videoPromptViolations(
            "Single controlled pan. Single controlled pan.",
            expectedMovement: .pan,
            expectedMovementDetail: nil
        ).isEmpty)
        #expect(ProductionPromptPolicy.videoPromptViolations(
            "Single pedestal rise.",
            expectedMovement: .other,
            expectedMovementDetail: "single pedestal rise"
        ).isEmpty)
        #expect(!ProductionPromptPolicy.videoPromptViolations(
            "Single pedestal rise. The camera pans right.",
            expectedMovement: .other,
            expectedMovementDetail: "single pedestal rise"
        ).isEmpty)
    }

    @Test("composer scopes ledger objects to each shot")
    func composerScopesLedgerObjects() async throws {
        let bible = try Bible(project: "prompt-test", generated: "2026-09-09", generator: "test",
            characters: [Character(id: "ari", name: "Ari", visualPrompt: "a", sheets: ["front": "bible/ari/front.png"]),
                         Character(id: "bea", name: "Bea", visualPrompt: "b", sheets: ["front": "bible/bea/front.png"])],
            props: [Prop(id: "telescope", name: "Telescope", visualPrompt: "t"), Prop(id: "watering_can", name: "Watering can", visualPrompt: "w")],
            locations: [Location(id: "observatory", name: "Observatory", visualPrompt: "o", sheets: ["wide": "bible/observatory/wide.png"]),
                        Location(id: "greenhouse", name: "Greenhouse", visualPrompt: "g", sheets: ["wide": "bible/greenhouse/wide.png"])])
        let first = try Self.projection(bible: bible, entityIDs: ["ari", "observatory", "telescope"], id: "shot-first")
        let second = try Self.projection(bible: bible, entityIDs: ["bea", "greenhouse", "watering_can"], id: "shot-second")
        let ledger = Ledger(objects: [
            "film": ["grain": Attribute(tag: "fine film grain", locked: true)],
            "look": ["palette": Attribute(tag: "restrained amber palette", locked: true)],
            "character:ari": ["wardrobe": Attribute(tag: "Ari wears a blue wool coat", locked: true)],
            "character:bea": ["wardrobe": Attribute(tag: "Bea wears a green silk dress", locked: true)],
            "location:observatory": ["set": Attribute(tag: "brass observatory interior", locked: true)],
            "location:greenhouse": ["set": Attribute(tag: "glass greenhouse interior", locked: true)],
            "prop:telescope": ["finish": Attribute(tag: "weathered brass telescope", locked: true)],
            "prop:watering_can": ["finish": Attribute(tag: "red enamel watering can", locked: true)],
            "shot:shot-first": ["weather": Attribute(tag: "rain traces on the window", locked: true)],
            "shot:shot-second": ["weather": Attribute(tag: "sunlight through wet leaves", locked: true)],
        ])
        let project = try Self.project(ledger: ledger)
        defer { try? FileManager.default.removeItem(at: project) }

        let firstPrompt = try await PromptComposer.compose(
            intent: "Ari enters the observatory.", modality: .image, modelId: "openai/gpt-image-2",
            projectDir: project, shot: first).text
        let secondPrompt = try await PromptComposer.compose(
            intent: "Bea enters the greenhouse.", modality: .image, modelId: "openai/gpt-image-2",
            projectDir: project, shot: second).text

        for expected in ["fine film grain", "restrained amber palette"] {
            #expect(firstPrompt.contains(expected))
            #expect(secondPrompt.contains(expected))
        }
        for expected in [
            "Ari wears a blue wool coat",
            "brass observatory interior", "weathered brass telescope", "rain traces on the window",
        ] {
            #expect(firstPrompt.contains(expected))
            #expect(!secondPrompt.contains(expected))
        }
        for expected in [
            "Bea wears a green silk dress",
            "glass greenhouse interior", "red enamel watering can", "sunlight through wet leaves",
        ] {
            #expect(secondPrompt.contains(expected))
            #expect(!firstPrompt.contains(expected))
        }
    }

    @Test("audio compilation excludes visual ledger directives")
    func audioExcludesVisualLedger() async throws {
        let ledger = Ledger(objects: [
            "look": ["palette": Attribute(tag: "restrained amber palette", locked: true)],
            "character:performer": ["wardrobe": Attribute(tag: "blue wool coat", locked: true)],
        ])
        let project = try Self.project(ledger: ledger)
        let editor = EditorViewModel()
        editor.projectURL = project
        defer { Self.removeProject(project, editor: editor) }

        let prompt = try await PromptCompiler.compile(
            intent: "Sparse room tone with a distant train.",
            modelId: "elevenlabs/sound-effects",
            modality: .audio,
            editor: editor
        ).text

        #expect(prompt == "Sparse room tone with a distant train.")
        #expect(!prompt.contains("amber palette"))
        #expect(!prompt.contains("blue wool coat"))
    }

    @Test("composer applies approved style without overriding the shot camera")
    func approvedStyleDoesNotOverrideShotCamera() async throws {
        let brief = try Brief(
            project: "prompt-test",
            generated: "2026-09-09",
            mission: .artPiece,
            targetPlatform: "film",
            aspectRatio: .landscape16x9,
            projectMode: "section",
            conceptType: .narrative,
            visualMedium: .liveActionStylized,
            visualMediumNotes: "A theatrical practical-light treatment with restrained color separation.",
            figures: .artistOnly,
            lyricsIntegration: .metaphorical,
            directorPattern: "one-shot-ok-go-precision"
        )
        let project = try Self.project(ledger: Ledger(), brief: brief)
        defer { try? FileManager.default.removeItem(at: project) }
        let root = try #require(DataRootResolver.dataRoot(of: project))
        let design = try ProductionDesign(project: "prompt-test", generated: "2026-09-09", generator: "test",
            visualMedium: .liveActionStylized, colorScript: ["verse": "daylight and practicals"])
        try ProductionStyleStoreV1.write(design: design, selection: .init(
            directorID: "director-wes-anderson-symmetry-deadpan", overrides: [
                .init(dimension: .lighting,
                    value: "A fully pre-lit set with constant exposure and a fixed light field.",
                    reason: "Use the explicitly selected practical-light treatment.",
                    verification: .init(scope: .frame, evidenceKind: .image, criterion: "Constant exposure in the fixed light field.")),
                .init(dimension: .color, value: "A stable daylight/practical mix.",
                    reason: "Keep the approved daylight and practical color balance.",
                    verification: .init(scope: .frame, evidenceKind: .image, criterion: "Stable daylight/practical balance.")),
                .init(dimension: .camera, value: "continuous tracking shot",
                    reason: "Project camera guidance must defer to the individual shot."),
                .init(dimension: .composition, value: "extreme close-up",
                    reason: "Project composition guidance must defer to the planned full framing."),
            ]), clearStyle: false, dataRoot: root)
        try YAMLArtifactStore(dataRoot: root).save(
            Gates(project: "prompt-test", gates: ["production_design": Gate(approved: true)]), to: PipelineLayout.gatesFile)

        let prompt = try await PromptComposer.compose(
            intent: "The performer holds a precise opening pose.",
            modality: .image,
            modelId: "fal-ai/gpt-image-2.5/flare/text-to-image",
            projectDir: project,
            shot: try Self.projection()
        ).text

        #expect(prompt.contains("fully pre-lit set with constant exposure"))
        #expect(prompt.contains("stable daylight/practical mix"))
        #expect(prompt.contains("fixed light field"))
        #expect(prompt.contains("full framing"))
        #expect(prompt.contains("eye level, frontal"))
        #expect(!prompt.contains("extreme close-up"))
        #expect(!prompt.contains("continuous tracking shot"))
        #expect(!prompt.contains("Steadicam / gimbal long take"))
        #expect(!prompt.contains("synchronized lateral dolly"))
        #expect(!prompt.contains("single long crane move"))
    }

    @Test("host composer compiles the exact typed reference order")
    func compilerUsesTypedReferencePlan() async throws {
        let context = PromptComposer.VideoContext(
            modeID: "reference-to-video",
            dialect: VideoPromptDialectV1(
                id: "seedance-2.5",
                version: 1,
                family: .seedance,
                evidence: "fixture"
            ),
            references: [
                VideoPromptReferenceV1(
                    planIndex: 0,
                    modalityIndex: 1,
                    modality: .image,
                    role: .character,
                    semanticJobID: "character.identity",
                    assetID: "bea-profile",
                    entityID: "bea",
                    viewID: "profile"
                ),
                VideoPromptReferenceV1(
                    planIndex: 1,
                    modalityIndex: 2,
                    modality: .image,
                    role: .character,
                    semanticJobID: "character.identity",
                    assetID: "bea-front",
                    entityID: "bea",
                    viewID: "front"
                ),
            ],
            startState: "Bea faces left.",
            endState: "Bea faces camera.",
            blocking: ["bea: center frame"],
            timedActionBeats: [],
            continuityLocks: ["coat remains fastened"],
            transitionIntent: nil
        )

        let prompt = try await PromptComposer.compose(
            intent: "Bea turns toward camera.",
            modality: .video,
            modelId: "bytedance/seedance-2.5/reference-to-video",
            projectDir: nil,
            shot: try Self.projection(action: "Bea turns toward camera", scale: "medium", composition: "medium framing"),
            videoContext: context
        ).text

        #expect(prompt.contains("@Image1 defines <bea / profile>"))
        #expect(prompt.contains("@Image2 defines <bea / front>"))
        #expect(!prompt.contains("@Image3"))
        #expect(prompt.contains("FIRST FRAME: Bea faces left"))
        #expect(prompt.contains("ENDING STATE: Bea faces camera"))
    }
}
