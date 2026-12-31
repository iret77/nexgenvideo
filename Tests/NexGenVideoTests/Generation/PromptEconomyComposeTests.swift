import Foundation
import Testing
import NexGenEngine
@testable import NexGenVideo

/// Knowledge 3.6.0 economy on the host compile path: a pinned project states the approved action and
/// leaves camera, continuity locks and the match-action cue to the model unless they are steered.
@Suite("prompt compose: knowledge 3.6.0 economy")
@MainActor
struct PromptEconomyComposeTests {
    private static func shot() throws -> PromptComposer.ShotProjection {
        try PromptComposerShotTests.projection(action: "the performer raises one hand", movement: .dollyIn)
    }

    /// The plan's own locks and transition, stated only when steered.
    private static func planContext() throws -> PromptComposer.VideoContext {
        .init(modeID: "text-to-video",
              dialect: try PromptDialectRegistry.requireVideoDialect(modelID: "fal/seedance-2.0", modeID: "text-to-video"),
              references: [], startState: "", endState: "", blocking: [], timedActionBeats: [],
              continuityLocks: ["red jacket remains zipped"], transitionIntent: "cut on the raised hand")
    }

    private static func project(technique: ProductionTechniqueV1?) throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("prompt-economy-\(UUID().uuidString)", isDirectory: true)
        let root = try ProjectScaffold.initProject(home: home, name: "economy-test")
        try ProductionPlanningAcceptanceFixture.pin(.v3_6_0, dataRoot: root)
        if let technique {
            try ProductionTechniqueStoreV1.record(
                technique: technique,
                status: .confirmed,
                recommended: technique,
                reason: "One steered axis at most.",
                phase: "brief",
                answer: .init(
                    sectionID: "production_technique",
                    question: "Which prompting technique?",
                    optionIDs: ["A", "B", "C"],
                    selectedOptionIDs: [technique.rawValue],
                    answer: technique.title
                ),
                dataRoot: root
            )
        }
        return home
    }

    private static func compose(
        _ shot: PromptComposer.ShotProjection,
        home: URL,
        modelId: String = "fal/seedance-2.0",
        steering: [PromptSteeringV1] = [],
        videoContext: PromptComposer.VideoContext? = nil
    ) async throws -> PromptComposer.Composition {
        try await PromptComposer.compose(
            intent: "the performer runs away while the camera pans right",
            modality: .video,
            modelId: modelId,
            projectDir: home,
            shot: shot,
            videoContext: videoContext,
            steering: steering
        )
    }

    private static func recordAndLoad(
        _ composition: PromptComposer.Composition,
        root: URL,
        modelID: String = "fal/seedance-2.0",
        dialectID: String = "seedance"
    ) throws -> ProductionCompiledPromptStore.Record {
        let binding = PromptBinding(
            projectKey: "economy-test", shotId: "none", shotFingerprint: "none",
            promptDialectID: dialectID, promptDialectVersion: 1,
            promptIRSHA256: try #require(composition.sourceIRSHA256),
            projectionSHA256: try ProductionCompiledPromptStore.projectionSHA256(composition.projection)
        )
        let compiled = CompiledPrompt(
            text: composition.text, token: "economy-test", notes: [], binding: binding,
            sourceIRData: composition.sourceIRData, projection: composition.projection
        )
        let reference = try ProductionCompiledPromptStore.record(
            compiled, modelID: modelID, modality: "video", projectID: "economy-test", dataRoot: root
        )
        return try ProductionCompiledPromptStore.load(reference, dataRoot: root)
    }

    @Test("an unsteered 3.6.0 prompt states the action and leaves the model-owned axes out")
    func unsteeredPromptStatesTheCore() async throws {
        let shot = try Self.shot()
        let home = try Self.project(technique: .captionSpine)
        defer { try? FileManager.default.removeItem(at: home) }

        let composition = try await Self.compose(shot, home: home, videoContext: try Self.planContext())
        let text = composition.text

        #expect(text.contains("the performer raises one hand"))
        #expect(!text.contains("single controlled dolly-in"))
        #expect(!text.contains("red jacket remains zipped"))
        #expect(!text.contains("OUTPUT:"))
        let projection = try #require(composition.projection)
        #expect(projection.revision == ProductionKnowledgeRevisionV1.v3_6_0)
        #expect(projection.technique == ProductionTechniqueV1.captionSpine)
        #expect(projection.steering.isEmpty)
        #expect(ProductionPromptPolicy.videoPromptViolations(
            text,
            expectedMovement: .dollyIn,
            expectedMovementDetail: nil,
            projectsCamera: false
        ).isEmpty)
    }

    @Test("a steered axis enters the 3.6.0 prompt verbatim from the plan")
    func steeredAxesEnterThePrompt() async throws {
        let shot = try Self.shot()
        let home = try Self.project(technique: .blockStructure)
        defer { try? FileManager.default.removeItem(at: home) }
        let steering = [
            PromptSteeringV1(axis: .continuityLocks, reason: .canon, basis: "The treatment locks the jacket."),
            PromptSteeringV1(axis: .camera, reason: .deliberateLook, basis: "The push-in carries the reveal."),
        ]

        let composition = try await Self.compose(shot, home: home, steering: steering, videoContext: try Self.planContext())
        let projection = try #require(composition.projection)

        #expect(composition.text.contains("single controlled dolly-in"))
        #expect(composition.text.contains("red jacket remains zipped"))
        #expect(projection.steering.map(\.axis) == [.camera, .continuityLocks])
    }

    @Test("the planned transition enters the prompt exactly when the match-action cue is steered",
          arguments: [ProductionTechniqueV1.captionSpine, .blockStructure])
    func transitionNeedsItsSteering(technique: ProductionTechniqueV1) async throws {
        let shot = try Self.shot(), context = try Self.planContext()
        let home = try Self.project(technique: technique)
        defer { try? FileManager.default.removeItem(at: home) }
        let cue = PromptSteeringV1(axis: .matchActionCue, reason: .canon, basis: "The edit joins both shots on this gesture.")

        let without = try await Self.compose(shot, home: home, videoContext: context)
        let with = try await Self.compose(shot, home: home, steering: [cue], videoContext: context)

        #expect(!without.text.contains("cut on the raised hand"))
        #expect(with.text.contains("cut on the raised hand"))
    }

    @Test("a project without its technique compiles no video prompt")
    func techniqueIsGated() async throws {
        let shot = try Self.shot()
        let undecided = try Self.project(technique: nil)
        defer { try? FileManager.default.removeItem(at: undecided) }

        await #expect(throws: GateBlocked.self) {
            _ = try await Self.compose(shot, home: undecided)
        }
        let root = try #require(DataRootResolver.dataRoot(of: undecided))
        try PipelineTechniqueDecision.record(["technique": "A", "reason": "The simple action needs no camera cues."],
            phase: "treatment", dataRoot: root, input: nil)
        let first = try await Self.compose(shot, home: undecided)
        #expect(first.projection?.technique == .captionSpine)
    }

    @Test("the technique lays the prompt out and binds its record; an image prompt has no projection")
    func techniqueBindsTheRecord() async throws {
        let shot = try Self.shot()
        var bindings: [String] = []
        for technique in [ProductionTechniqueV1.blockStructure, .captionSpine] {
            let home = try Self.project(technique: technique)
            defer { try? FileManager.default.removeItem(at: home) }
            let compiled = try await Self.compose(shot, home: home)
            #expect(compiled.text.contains("ACTION: ") == (technique == .blockStructure))
            let record = try Self.recordAndLoad(compiled, root: try #require(DataRootResolver.dataRoot(of: home)))
            #expect(record.technique == technique)
            #expect(record.promptRevision == 1)
            bindings.append(try #require(record.binding.projectionSHA256))
        }
        #expect(Set(bindings).count == 2)

        #expect(try ProductionCompiledPromptStore.projectionSHA256(nil) == nil)
        let image = PromptBinding(projectKey: "economy-test", shotId: "none", shotFingerprint: "none")
        #expect(!String(decoding: try JSONEncoder().encode(image), as: UTF8.self).contains("projectionSHA256"))
    }

    @Test("Veo states the approved camera line in every 3.6.0 prompt and never invents one")
    func veoCameraLine() async throws {
        let shot = try Self.shot()
        let home = try Self.project(technique: .blockStructure)
        defer { try? FileManager.default.removeItem(at: home) }

        let veo = try await Self.compose(shot, home: home, modelId: "fal-ai/veo3.1/fast")
        let projection = try #require(veo.projection)
        #expect(projection.cameraDuty)
        #expect(projection.steering.isEmpty)
        #expect(veo.text.hasPrefix("OPTICS / CAMERA: "))
        #expect(veo.text.components(separatedBy: "single controlled dolly-in").count == 2)
        #expect(ProductionPromptPolicy.videoPromptViolations(
            veo.text, expectedMovement: .dollyIn, expectedMovementDetail: nil,
            projectsCamera: true
        ).isEmpty)
        // The same prompt without its camera line fails the gate's camera-duty check.
        let withoutCamera = veo.text.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
        #expect(!ProductionPromptPolicy.videoPromptViolations(
            withoutCamera, expectedMovement: .dollyIn, expectedMovementDetail: nil,
            projectsCamera: true
        ).isEmpty)

        // Seedance under the same project leaves the camera to the model.
        let seedance = try await Self.compose(shot, home: home)
        #expect(!seedance.text.contains("single controlled dolly-in"))

        // A free Veo compile has no approved camera: blocked before compile.
        do {
            _ = try await PromptComposer.compose(
                intent: "the performer raises one hand", modality: .video,
                modelId: "fal-ai/veo3.1/fast", projectDir: home
            )
            Issue.record("a free Veo compile ran without an approved camera")
        } catch let PromptComposer.ComposeError.lintBlocked(code, _) {
            #expect(code == "VEO_CAMERA_NOT_APPROVED")
        }

        // Without a production there is no approved camera to ask for: the generation panel's own words compile.
        let withoutProduction = try await PromptComposer.compose(
            intent: "the performer raises one hand", modality: .video, modelId: "fal-ai/veo3.1/fast", projectDir: nil
        )
        #expect(withoutProduction.text.contains("the performer raises one hand"))
        #expect(!withoutProduction.text.contains("OPTICS / CAMERA"))

        // Recorded in a production, the same prompt lacks its camera line and never passes the store's recompile.
        // Without a project it compiled with the current knowledge, so the production is pinned to that.
        let current = FileManager.default.temporaryDirectory
            .appendingPathComponent("prompt-economy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: current) }
        let root = try ProjectScaffold.initProject(home: current, name: "economy-test")
        #expect(throws: VideoPromptContainerErrorV1.veoCameraLineMissing) {
            try Self.recordAndLoad(withoutProduction, root: root, modelID: "fal-ai/veo3.1/fast", dialectID: "veo")
        }
    }

    @Test("a Production Design camera reaches a free compile only through a matching camera steering entry")
    func productionDesignCameraNeedsSteering() async throws {
        let home = try Self.project(technique: .blockStructure)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try #require(DataRootResolver.dataRoot(of: home))
        let store = YAMLArtifactStore(dataRoot: root)
        try store.save(try Brief(project: "economy-test", generated: "2026-10-17", mission: .demo,
            targetPlatform: "web", aspectRatio: .landscape16x9, projectMode: "beat", conceptType: .abstract,
            visualMedium: .liveActionRealistic, figures: .none, lyricsIntegration: .ignored), to: PipelineLayout.briefFile)
        let camera = "A slow continuous dolly approaches the subject"
        try ProductionStyleStoreV1.write(
            design: try ProductionDesign(project: "economy-test", generated: "2026-10-17", generator: "test",
                                         visualMedium: .liveActionRealistic, colorScript: ["opening": "amber"]),
            selection: .init(directorID: "director-wes-anderson-symmetry-deadpan",
                             overrides: [.init(dimension: .camera, value: camera, reason: "The approach replaces the static setup.")]),
            clearStyle: false, dataRoot: root)
        try store.save(Gates(project: "economy-test", gates: ["production_design": Gate(approved: true)]), to: PipelineLayout.gatesFile)

        func free(_ model: String, _ line: String?) async throws -> PromptComposer.Composition {
            try await PromptComposer.compose(intent: "the performer raises one hand", modality: .video, modelId: model,
                projectDir: home, steering: line.map {
                    [PromptSteeringV1(axis: .camera, reason: .deliberateLook, basis: "Production Design sets the approach.", camera: $0)]
                } ?? [])
        }
        let seedance = try await free("fal/seedance-2.0", nil)
        #expect(!seedance.text.localizedCaseInsensitiveContains("dolly"))
        let steered = try await free("fal/seedance-2.0", camera)
        #expect(steered.text.localizedCaseInsensitiveContains("dolly"))
        for (model, line, expected) in [("fal-ai/veo3.1/fast", nil, "VEO_CAMERA_NOT_APPROVED"),
                                        ("fal/seedance-2.0", "The camera holds still", "PROJECT_STYLE_CONFLICT")] as [(String, String?, String)] {
            do {
                _ = try await free(model, line)
                Issue.record("a free compile ignored the camera of Production Design")
            } catch let PromptComposer.ComposeError.lintBlocked(code, _) {
                #expect(code == expected)
            }
        }
    }

    @Test("a free 3.6.0 compile states a camera only from one camera steering entry, recorded with the prompt")
    func freeCompileCameraSteering() async throws {
        let home = try Self.project(technique: .blockStructure)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try #require(DataRootResolver.dataRoot(of: home))
        let veoModel = "fal-ai/veo3.1/fast"
        let cameraLine = "low, at shoulder height, the camera holds still"
        let steered = PromptSteeringV1(axis: .camera, reason: .deliberateLook,
                                       basis: "The look is locked off at shoulder height.", camera: cameraLine)

        func free(_ steering: [PromptSteeringV1]) async throws -> PromptComposer.Composition {
            try await PromptComposer.compose(
                intent: "the performer raises one hand", modality: .video,
                modelId: veoModel, projectDir: home, steering: steering
            )
        }

        // The steered camera is Veo's one camera line, and the record keeps the entry with it.
        let veo = try await free([steered])
        let projection = try #require(veo.projection)
        #expect(projection.cameraDuty)
        #expect(projection.steering == [steered])
        #expect(veo.text.components(separatedBy: cameraLine).count == 2)
        let record = try Self.recordAndLoad(veo, root: root)
        #expect(record.steering == [steered])

        // Without the entry the block stays, and the message says how to pass the camera.
        do {
            _ = try await free([])
            Issue.record("a free Veo compile ran without a camera")
        } catch let PromptComposer.ComposeError.lintBlocked(code, message) {
            #expect(code == "VEO_CAMERA_NOT_APPROVED")
            #expect(message.contains("{axis: camera, reason, basis, camera:"))
        }

        // A free compile steers only the camera, and only with its camera line.
        let offAxis = PromptSteeringV1(axis: .continuityLocks, reason: .canon, basis: "The treatment locks the jacket.")
        let noLine = PromptSteeringV1(axis: .camera, reason: .canon, basis: "The treatment names the push-in.")
        for steering in [[offAxis], [noLine]] {
            do {
                _ = try await free(steering)
                Issue.record("a free compile accepted a steering entry off the camera axis or without its camera line")
            } catch let PromptComposer.ComposeError.lintBlocked(code, _) {
                #expect(code == "STEERING_WITHOUT_PLANNED_VIDEO")
            }
        }

        // A planned shot takes its camera from the plan, never from a steering entry.
        let shot = try Self.shot()
        do {
            _ = try await Self.compose(shot, home: home, modelId: veoModel, steering: [steered])
            Issue.record("a planned shot took its camera from a steering entry")
        } catch let PromptComposer.ComposeError.lintBlocked(code, _) {
            #expect(code == "STEERING_CAMERA_FROM_PLAN")
        }
    }
}
