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

    private static func project(pinned: Bool, technique: ProductionTechniqueV1?) throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("prompt-economy-\(UUID().uuidString)", isDirectory: true)
        let root = try ProjectScaffold.initProject(home: home, name: "economy-test")
        if pinned {
            try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: root, revision: .v3_6_0)
        }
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
        _ shot: Shot,
        home: URL,
        steering: [PromptSteeringV1] = []
    ) async throws -> PromptComposer.Composition {
        try await PromptComposer.compose(
            intent: "the performer runs away while the camera pans right",
            modality: .video,
            modelId: "fal/seedance-2.0",
            projectDir: home,
            shot: PromptComposer.ShotProjection(shot),
            steering: steering
        )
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
    }
}
