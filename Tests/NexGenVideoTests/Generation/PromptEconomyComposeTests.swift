import Foundation
import Testing
import NexGenEngine
@testable import NexGenVideo

/// Knowledge 3.6.0 economy on the host compile path: a pinned project states the approved action and
/// leaves camera, continuity locks and the match-action cue to the model unless they are steered.
@Suite("prompt compose: knowledge 3.6.0 economy")
@MainActor
struct PromptEconomyComposeTests {
    private static func shot() throws -> Shot {
        let plan = try ShotProductionPlan(
            primaryAction: "the performer raises one hand",
            cameraMovement: .dollyIn,
            narrativeBeat: .reaction,
            renderability: .green,
            matchActionCue: "raised hand reaches eye level",
            continuityLocks: ["red jacket remains zipped"]
        )
        return try PromptComposerShotTests.shot(height: .eyeLevel, framing: .full, productionPlan: plan)
    }

    private static func project(
        pinned: Bool,
        technique: ProductionTechniqueV1?,
        status: ProductionTechniqueStatusV1 = .confirmed
    ) throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("prompt-economy-\(UUID().uuidString)", isDirectory: true)
        let root = try ProjectScaffold.initProject(home: home, name: "economy-test")
        if pinned {
            try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: root, revision: .v3_6_0)
        }
        if let technique {
            try ProductionTechniqueStoreV1.record(
                technique: technique,
                status: status,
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
        _ shot: Shot,
        home: URL,
        modelId: String = "fal/seedance-2.0",
        steering: [PromptSteeringV1] = [],
        techniqueCandidate: ProductionTechniqueV1? = nil
    ) async throws -> PromptComposer.Composition {
        try await PromptComposer.compose(
            intent: "the performer runs away while the camera pans right",
            modality: .video,
            modelId: modelId,
            projectDir: home,
            shot: PromptComposer.ShotProjection(shot),
            steering: steering,
            techniqueCandidate: techniqueCandidate
        )
    }

    private static func recordAndLoad(
        _ composition: PromptComposer.Composition,
        root: URL
    ) throws -> ProductionCompiledPromptStore.Record {
        let binding = PromptBinding(
            projectKey: "economy-test", shotId: "none", shotFingerprint: "none",
            promptDialectID: "seedance", promptDialectVersion: 1,
            promptIRSHA256: try #require(composition.sourceIRSHA256),
            projectionSHA256: try ProductionCompiledPromptStore.projectionSHA256(composition.projection)
        )
        let compiled = CompiledPrompt(
            text: composition.text, token: "economy-test", notes: [], binding: binding,
            sourceIRData: composition.sourceIRData, projection: composition.projection
        )
        let reference = try ProductionCompiledPromptStore.record(
            compiled, modelID: "fal/seedance-2.0", modality: "video", projectID: "economy-test", dataRoot: root
        )
        return try ProductionCompiledPromptStore.load(reference, dataRoot: root)
    }

    @Test("an unsteered 3.6.0 prompt states the action and leaves the model-owned axes out")
    func unsteeredPromptStatesTheCore() async throws {
        let shot = try Self.shot()
        let home = try Self.project(pinned: true, technique: .captionSpine)
        defer { try? FileManager.default.removeItem(at: home) }

        let composition = try await Self.compose(shot, home: home)
        let text = composition.text

        #expect(text.contains("Single approved subject action: the performer raises one hand"))
        #expect(!text.contains("single controlled dolly-in"))
        #expect(!text.contains("Match-action cue"))
        #expect(!text.contains("Continuity lock: red jacket remains zipped"))
        #expect(!text.contains("OUTPUT:"))
        let projection = try #require(composition.projection)
        #expect(projection.revision == ProductionKnowledgeRevisionV1.v3_6_0)
        #expect(projection.technique == ProductionTechniqueV1.captionSpine)
        #expect(projection.steering.isEmpty)
        #expect(ComplianceLinter.lintLockedDirectives(
            text,
            lockedDirectives: shot.requiredVideoPromptDirectives(revision: .v3_6_0)
        ).isEmpty)
        #expect(ProductionPromptPolicy.videoPromptViolations(
            text,
            expectedMovement: .dollyIn,
            expectedMovementDetail: nil,
            revision: .v3_6_0,
            projectsCamera: false
        ).isEmpty)
    }

    @Test("a steered axis enters the 3.6.0 prompt verbatim from the plan")
    func steeredAxesEnterThePrompt() async throws {
        let shot = try Self.shot()
        let home = try Self.project(pinned: true, technique: .blockStructure)
        defer { try? FileManager.default.removeItem(at: home) }
        let steering = [
            PromptSteeringV1(axis: .matchActionCue, reason: .canon, basis: "The edit cuts on the raised hand."),
            PromptSteeringV1(axis: .camera, reason: .deliberateLook, basis: "The push-in carries the reveal."),
        ]

        let composition = try await Self.compose(shot, home: home, steering: steering)
        let projection = try #require(composition.projection)

        #expect(composition.text.contains("single controlled dolly-in"))
        #expect(composition.text.contains("Match-action cue: raised hand reaches eye level"))
        #expect(!composition.text.contains("Continuity lock: red jacket remains zipped"))
        #expect(projection.steering.map(\.axis) == [.camera, .matchActionCue])
        #expect(ComplianceLinter.lintLockedDirectives(
            composition.text,
            lockedDirectives: shot.videoProductionPromptRequirements(projection: projection)
        ).isEmpty)
    }

    @Test("legacy projects reject steering, and a 3.6.0 project needs its technique first")
    func steeringAndTechniqueAreGated() async throws {
        let shot = try Self.shot()
        let legacy = try Self.project(pinned: false, technique: nil)
        defer { try? FileManager.default.removeItem(at: legacy) }
        let undecided = try Self.project(pinned: true, technique: nil)
        defer { try? FileManager.default.removeItem(at: undecided) }
        let camera = [PromptSteeringV1(axis: .camera, reason: .canon, basis: "The treatment names the push-in.")]

        await #expect(throws: PromptEconomyErrorV1.steeringWithoutEconomy) {
            _ = try await Self.compose(shot, home: legacy, steering: camera)
        }
        let plain = try await Self.compose(shot, home: legacy)
        #expect(plain.text.contains("single controlled dolly-in"))
        #expect(plain.text.contains("Match-action cue: raised hand reaches eye level"))
        #expect(plain.text.contains("OUTPUT:"))
        #expect(plain.projection == VideoPromptProjectionV1.legacy)

        await #expect(throws: GateBlocked.self) {
            _ = try await Self.compose(shot, home: undecided)
        }
        let root = try #require(DataRootResolver.dataRoot(of: undecided))
        try PipelineTechniqueDecision.record(["technique": "A", "reason": "The simple action needs no camera cues."],
            phase: "treatment", dataRoot: root, input: nil)
        let first = try await Self.compose(shot, home: undecided)
        #expect(first.projection?.technique == .captionSpine)
        #expect(first.projection?.techniqueCandidate == false)
        await #expect(throws: PromptComposer.ComposeError.self) {
            _ = try await Self.compose(shot, home: undecided, techniqueCandidate: .blockStructure)
        }
    }

    @Test("a technique candidate compiles only while the technique is ASSUMED and never counts as a production compile")
    func techniqueCandidate() async throws {
        let shot = try Self.shot()
        let home = try Self.project(pinned: true, technique: .blockStructure, status: .assumed)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try #require(DataRootResolver.dataRoot(of: home))

        let production = try await Self.compose(shot, home: home)
        let candidate = try await Self.compose(shot, home: home, techniqueCandidate: .captionSpine)
        let productionProjection = try #require(production.projection)
        let candidateProjection = try #require(candidate.projection)
        #expect(productionProjection.technique == ProductionTechniqueV1.blockStructure)
        #expect(!productionProjection.techniqueCandidate)
        #expect(candidateProjection.technique == ProductionTechniqueV1.captionSpine)
        #expect(candidateProjection.techniqueCandidate)
        #expect(production.text.contains("ACTION: "))
        #expect(!candidate.text.contains("ACTION: "))
        #expect(candidate.text.contains("Single approved subject action: the performer raises one hand"))

        // The candidate is recorded first; it carries its origin and takes no production P number.
        let candidateRecord = try Self.recordAndLoad(candidate, root: root)
        let productionRecord = try Self.recordAndLoad(production, root: root)
        #expect(candidateRecord.techniqueCandidate == true)
        #expect(candidateRecord.technique == ProductionTechniqueV1.captionSpine)
        #expect(productionRecord.techniqueCandidate == nil)
        #expect(productionRecord.technique == ProductionTechniqueV1.blockStructure)
        #expect(productionRecord.promptRevision == 1)

        // A confirmed technique admits no candidate.
        let confirmed = try Self.project(pinned: true, technique: .blockStructure)
        defer { try? FileManager.default.removeItem(at: confirmed) }
        do {
            _ = try await Self.compose(shot, home: confirmed, techniqueCandidate: .captionSpine)
            Issue.record("a candidate compiled against a confirmed technique")
        } catch let PromptComposer.ComposeError.lintBlocked(code, _) {
            #expect(code == "TECHNIQUE_CANDIDATE_NOT_ASSUMED")
        }
    }

    @Test("a candidate compile of the assumed technique and the production compile after confirming it are two records")
    func candidateThenConfirmedTechnique() async throws {
        let shot = try Self.shot()
        let home = try Self.project(pinned: true, technique: .blockStructure, status: .assumed)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try #require(DataRootResolver.dataRoot(of: home))

        // B is ASSUMED; the director's draft-batch test compiles B as the candidate.
        let candidate = try await Self.compose(shot, home: home, techniqueCandidate: .blockStructure)
        let candidateRecord = try Self.recordAndLoad(candidate, root: root)
        #expect(candidateRecord.techniqueCandidate == true)

        // The director confirms B; the production compile states the same text.
        try ProductionTechniqueStoreV1.record(
            technique: .blockStructure, status: .confirmed, recommended: .blockStructure,
            reason: "One steered axis at most.", phase: "brief",
            answer: .init(sectionID: "production_technique", question: "Which prompting technique?",
                          optionIDs: ["A", "B", "C"], selectedOptionIDs: ["B"],
                          answer: ProductionTechniqueV1.blockStructure.title),
            dataRoot: root
        )
        let production = try await Self.compose(shot, home: home)
        #expect(production.text == candidate.text)
        let productionRecord = try Self.recordAndLoad(production, root: root)
        #expect(productionRecord.techniqueCandidate == nil)
        #expect(productionRecord.promptRevision == 1)
        #expect(productionRecord.binding.projectionSHA256 != candidateRecord.binding.projectionSHA256)

        // Address and token are bound to the projection: two files, two tokens, the candidate intact.
        let candidatePath = try ProductionCompiledPromptStore.path(
            binding: candidateRecord.binding, modelID: candidateRecord.modelID, text: candidateRecord.text)
        let productionPath = try ProductionCompiledPromptStore.path(
            binding: productionRecord.binding, modelID: productionRecord.modelID, text: productionRecord.text)
        #expect(candidatePath != productionPath)
        let candidateToken = PromptCompiler.token(for: candidate.text, modelId: "fal/seedance-2.0", binding: candidateRecord.binding)
        let productionToken = PromptCompiler.token(for: production.text, modelId: "fal/seedance-2.0", binding: productionRecord.binding)
        #expect(candidateToken != productionToken)
        let reloaded = try ProductionCompiledPromptStore.recorded(
            binding: candidateRecord.binding, modelID: candidateRecord.modelID, text: candidateRecord.text, dataRoot: root)
        #expect(reloaded == candidateRecord)

        // A legacy binding keeps its address and token bytes: no projection field.
        let legacy = PromptBinding(projectKey: "economy-test", shotId: "none", shotFingerprint: "none")
        let legacyData = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: legacyData, as: UTF8.self).contains("projectionSHA256"))
        #expect(try ProductionCompiledPromptStore.projectionSHA256(VideoPromptProjectionV1.legacy) == nil)
    }

    @Test("Veo states the approved camera line in every 3.6.0 prompt and never invents one")
    func veoCameraLine() async throws {
        let shot = try Self.shot()
        let home = try Self.project(pinned: true, technique: .blockStructure)
        defer { try? FileManager.default.removeItem(at: home) }

        let veo = try await Self.compose(shot, home: home, modelId: "fal-ai/veo3.1/fast")
        let projection = try #require(veo.projection)
        #expect(projection.cameraDuty)
        #expect(projection.steering.isEmpty)
        #expect(veo.text.hasPrefix("OPTICS / CAMERA: "))
        #expect(veo.text.components(separatedBy: "single controlled dolly-in").count == 2)
        let required = shot.requiredVideoPromptDirectives(revision: .v3_6_0, cameraDuty: true)
        #expect(required.contains("single controlled dolly-in"))
        #expect(ComplianceLinter.lintLockedDirectives(veo.text, lockedDirectives: required).isEmpty)
        #expect(ProductionPromptPolicy.videoPromptViolations(
            veo.text, expectedMovement: .dollyIn, expectedMovementDetail: nil,
            revision: .v3_6_0, projectsCamera: true
        ).isEmpty)
        // The same prompt without its camera line fails the gate's camera-duty check.
        let withoutCamera = veo.text.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
        #expect(!ComplianceLinter.lintLockedDirectives(withoutCamera, lockedDirectives: required).isEmpty)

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
    }

    @Test("a free 3.6.0 compile states a camera only from one camera steering entry, recorded with the prompt")
    func freeCompileCameraSteering() async throws {
        let home = try Self.project(pinned: true, technique: .blockStructure)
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
