import Foundation
import Testing
@testable import NexGenEngine

@Suite("Prompt economy (knowledge 3.6.0)")
struct PromptEconomyTests {
    @Test("a free compile's camera steering carries its camera line, on the camera axis only")
    func freeCameraSteering() throws {
        let free = PromptSteeringV1(axis: .camera, reason: .deliberateLook, basis: "Locked-off frames carry the look.",
                                    camera: "low, at shoulder height, the camera holds still")
        let projection = try VideoPromptProjectionV1(revision: .v3_6_0, steering: [free])
        #expect(projection.steering == [free])
        #expect(projection.projects(.camera))
        #expect(throws: PromptEconomyErrorV1.cameraOffAxis("continuity_locks")) {
            _ = try VideoPromptProjectionV1(revision: .v3_6_0, steering: [
                PromptSteeringV1(axis: .continuityLocks, reason: .canon, basis: "fixture", camera: "low"),
            ])
        }
        #expect(throws: PromptEconomyErrorV1.cameraOffAxis("camera")) {
            _ = try VideoPromptProjectionV1(revision: .v3_6_0, steering: [
                PromptSteeringV1(axis: .camera, reason: .canon, basis: "fixture", camera: " "),
            ])
        }

        // The camera line round-trips; an entry without one keeps its pre-3.6 bytes.
        let decoded = try JSONDecoder().decode(PromptSteeringV1.self, from: JSONEncoder().encode(free))
        #expect(decoded == free)
        let planned = PromptSteeringV1(axis: .camera, reason: .canon, basis: "fixture")
        let plannedData = try JSONEncoder().encode(planned)
        let plannedBytes = String(decoding: plannedData, as: UTF8.self)
        #expect(!plannedBytes.contains("\"camera\":"))
    }

    @Test("steering is one entry per axis with a basis")
    func steeringValidation() throws {
        let camera = PromptSteeringV1(axis: .camera, reason: .canon, basis: "Treatment: the camera rises with the kite.")
        let locks = PromptSteeringV1(axis: .continuityLocks, reason: .failedBatch, basis: "TK02 batch: scarf swapped sides.")
        let projection = try VideoPromptProjectionV1(revision: .v3_6_0, steering: [locks, camera])
        #expect(projection.steering.map(\.axis) == [.camera, .continuityLocks])
        #expect(projection.projects(.camera))
        #expect(projection.projects(.continuityLocks))
        #expect(!projection.projects(.matchActionCue))
        #expect(!projection.projects(.rescueCut))

        #expect(throws: PromptEconomyErrorV1.duplicateAxis("camera")) {
            _ = try VideoPromptProjectionV1(revision: .v3_6_0, steering: [camera, camera])
        }
        #expect(throws: PromptEconomyErrorV1.missingBasis("rescue_cut")) {
            _ = try VideoPromptProjectionV1(
                revision: .v3_6_0,
                steering: [PromptSteeringV1(axis: .rescueCut, reason: .deliberateLook, basis: " ")]
            )
        }
        #expect(try VideoPromptProjectionV1(revision: .v3_6_0, technique: .blockStructure).technique == .blockStructure)
    }

    @Test("3.6.0 states the approved action and adds each model-owned axis only when steered")
    func planDirectiveProjection() throws {
        let plan = try ShotProductionPlan(
            primaryAction: "Ari turns toward Bea.",
            cameraMovement: .pan,
            renderability: .yellow,
            risks: [.fineMotorHands],
            rescueCut: "Cut to the reaction close-up.",
            matchActionCue: "Hand reaches the latch.",
            continuityLocks: ["Scarf on the left shoulder"]
        )
        #expect(plan.providerDirectives(projection: .unsteered(.v3_6_0))
            == ["Single approved subject action: Ari turns toward Bea."])

        let everyAxis = try VideoPromptProjectionV1(
            revision: .v3_6_0,
            steering: PromptSteeringAxisV1.allCases.map { axis -> PromptSteeringV1 in
                PromptSteeringV1(axis: axis, reason: .canon, basis: "fixture")
            }
        )
        #expect(plan.providerDirectives(projection: everyAxis) == [
            "Single approved subject action: Ari turns toward Bea.",
            "Continuity lock: Scarf on the left shoulder",
            "Match-action cue: Hand reaches the latch.",
            "Approved rescue-cut fallback: Cut to the reaction close-up.",
        ])

        let cue = try VideoPromptProjectionV1(revision: .v3_6_0, steering: [
            PromptSteeringV1(axis: .matchActionCue, reason: .canon, basis: "The edit cuts on the latch."),
        ])
        #expect(plan.providerDirectives(projection: cue) == [
            "Single approved subject action: Ari turns toward Bea.",
            "Match-action cue: Hand reaches the latch.",
        ])
    }

    @Test("shot requirements: the core plus the steered camera line")
    func shotRequirements() throws {
        let plan = try ShotProductionPlan(
            primaryAction: "The subject crosses the doorway.",
            cameraMovement: .static,
            narrativeBeat: .action,
            renderability: .green,
            continuityLocks: ["subject exits screen-right"]
        )
        let shot = try Shot(
            id: "s001",
            section: "scene",
            timeStart: 0,
            timeEnd: 8,
            durationS: 8,
            type: .establishing,
            sourceMode: .generated,
            description: "A direct production test shot.",
            visualPrompt: "Static wide shot of a subject crossing a doorway.",
            mood: "controlled",
            productionPlan: plan
        )
        let core = ["Single approved subject action: The subject crosses the doorway."]
        #expect(shot.videoProductionPromptRequirements(projection: .unsteered(.v3_6_0)) == core)
        #expect(shot.requiredVideoPromptDirectives(revision: .v3_6_0) == core)

        let camera = try VideoPromptProjectionV1(revision: .v3_6_0, steering: [
            PromptSteeringV1(axis: .camera, reason: .deliberateLook, basis: "Locked-off frames carry the look."),
        ])
        #expect(shot.videoProductionPromptRequirements(projection: camera) == ["locked-off static camera"] + core)
    }

    @Test("3.6.0 camera policy: the approved movement once when steered, otherwise none")
    func cameraPolicy() {
        let steered = "ACTION: Ari turns toward Bea. Single controlled pan."
        let unsteered = "ACTION: Ari turns toward Bea."
        func violations(
            _ prompt: String,
            _ projectsCamera: Bool?
        ) -> [String] {
            ProductionPromptPolicy.videoPromptViolations(
                prompt,
                expectedMovement: .pan,
                expectedMovementDetail: nil,
                projectsCamera: projectsCamera
            )
        }
        #expect(violations(unsteered, false).isEmpty)
        #expect(!violations(steered, false).isEmpty)
        #expect(violations(steered, true).isEmpty)
        #expect(!violations(unsteered, true).isEmpty)
        #expect(violations(steered, nil).isEmpty)
        #expect(violations(unsteered, nil).isEmpty)
        #expect(!violations("ACTION: Ari turns toward Bea. Single controlled tilt.", nil).isEmpty)
    }
}
