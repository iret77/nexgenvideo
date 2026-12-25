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
        #expect(!VideoPromptProjectionV1.unsteered(.v3_6_0).projects(.camera))

        #expect(throws: PromptEconomyErrorV1.duplicateAxis("camera")) {
            _ = try VideoPromptProjectionV1(revision: .v3_6_0, steering: [camera, camera])
        }
        #expect(throws: PromptEconomyErrorV1.missingBasis("continuity_locks")) {
            _ = try VideoPromptProjectionV1(
                revision: .v3_6_0,
                steering: [PromptSteeringV1(axis: .continuityLocks, reason: .deliberateLook, basis: " ")]
            )
        }
        #expect(try VideoPromptProjectionV1(revision: .v3_6_0, technique: .blockStructure).technique == .blockStructure)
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

    @Test("a steered camera states one movement: a planned detail that names a second one is refused", arguments: [
        (.pan, "slowly toward the singer holding a handheld microphone", true),
        (.pan, "pan right, then the camera rises above the crowd", false),
        (.pan, "pan left, then pan right", false),
        (.pan, "slow, then the camera tilts up", false),
        (.crane, "the camera rises vertically over the roofs", true),
        (.static, "then the camera drifts", false),
        (.other, "single pedestal rise", true),
        (.other, "single pedestal rise, then zoom in", false),
    ] as [(CameraMovement, String, Bool)])
    func plannedDetailNamesOneMovement(movement: CameraMovement, detail: String, accepted: Bool) {
        let violations = ProductionPromptPolicy.videoPromptViolations(
            "ACTION: Ari waits. \(movement.promptProse(detail: detail)).",
            expectedMovement: movement, expectedMovementDetail: detail, projectsCamera: true)
        #expect(violations.isEmpty == accepted)
    }
}
