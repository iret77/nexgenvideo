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

    @Test("a steered camera's planned detail is taken as written, whatever it names", arguments: [
        "Pan right to the statue on a marble pedestal.",
        "Pan right as the singer tilts up her chin.",
        "The camera follows the singer in one slow pan right.",
    ])
    func plannedDetailIsNotSearched(detail: String) {
        func violations(_ rest: String) -> [String] {
            ProductionPromptPolicy.videoPromptViolations(
                "\(CameraMovement.pan.promptProse(detail: detail)) \(rest)",
                expectedMovement: .pan, expectedMovementDetail: detail, projectsCamera: true)
        }
        #expect(violations("ACTION: Ari waits.").isEmpty)
        #expect(!violations("ACTION: Ari waits. The camera tilts up.").isEmpty)
    }

    @Test("a person or an object that moves is no camera movement", arguments: [
        ("A statue stands on a marble pedestal.", false),
        ("A statue on the pedestal down the hall.", true),
        ("The singer tilts up her chin.", true),
        ("She looks into the camera and tilts up her chin.", true),
        ("Medium shot of the singer tilting up her chin.", true),
        ("The camera is static as the singer tilts up her chin.", true),
        ("The crowd pushes in from the left.", true),
        ("The moon orbits around the planet.", true),
    ])
    func movingSubjects(prompt: String, isRead: Bool) {
        #expect(ProductionPromptPolicy.stillPromptViolations(prompt).isEmpty)
        #expect(ProductionPromptPolicy.videoPromptViolations(prompt, expectedMovement: .static, expectedMovementDetail: nil,
            projectsCamera: false).isEmpty)
        #expect(ProductionPromptPolicy.movementsToRead(in: prompt).isEmpty != isRead)
    }

    @Test("a camera that moves stays refused, however the sentence names it", arguments: [
        "Slow pedestal up.", "The camera pedestals up.", "Static subject, tilt up.", "Tilt up her body to her face.",
        "The camera tilts up her body.", "The camera follows the singer and tilts up.", "The camera holds, then tilts up.",
        "The singer sings with a slow tilt up.", "Wide shot of the alley, tilting up to the roof.", "We tilt up to the tower.",
        "A quiet street, tilting up to the roof.", "Slowly push in on the ring.", "Pull back to reveal the hall.", "Pan left.",
    ])
    func movingCamera(prompt: String) {
        #expect(!ProductionPromptPolicy.stillPromptViolations(prompt).isEmpty)
        #expect(!ProductionPromptPolicy.videoPromptViolations(prompt, expectedMovement: .static, expectedMovementDetail: nil,
            projectsCamera: false).isEmpty)
        #expect(ProductionPromptPolicy.movementsToRead(in: prompt).isEmpty)
    }

    @Test("a handheld prop is no camera movement, a handheld camera is one")
    func handheldProp() {
        func violations(_ prompt: String) -> [String] {
            ProductionPromptPolicy.videoPromptViolations(prompt, expectedMovement: .pan, expectedMovementDetail: nil, projectsCamera: false)
        }
        #expect(violations("ACTION: Ari sings into a handheld microphone.").isEmpty)
        #expect(!violations("ACTION: Ari sings. Handheld camera.").isEmpty)
    }
}
