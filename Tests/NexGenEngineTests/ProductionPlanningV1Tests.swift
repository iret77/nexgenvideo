import Foundation
import Testing
@testable import NexGenEngine

@Suite("Production planning v2")
struct ProductionPlanningV1Tests {
    private let shotID = "shot-00000000-0000-0000-0000-000000000001"
    private let projectID = "planning-fixture"

    @Test func rationalTimebaseRejectsUnrepresentableFramesAndOverflow() throws {
        try RationalTimebaseV1(ticksPerSecond: 24_000, fpsNumerator: 24_000, fpsDenominator: 1_001).validate()
        #expect(throws: ProductionPlanningError.self) {
            try RationalTimebaseV1(ticksPerSecond: 24, fpsNumerator: 25).validate()
        }
        #expect(throws: ProductionPlanningError.self) {
            try RationalTimebaseV1(ticksPerSecond: 24, fpsNumerator: 24, fpsDenominator: Int64.max).validate()
        }
        #expect(throws: ProductionPlanningError.self) {
            try PlanningValidation.end(start: Int64.max, duration: 1)
        }
    }

    @Test func threeMomentsRemainOneShotWithHalfOpenBoundaries() throws {
        let timing = timing(moments: [moment("m1", at: 0), moment("m2", at: 24), moment("m3", at: 48)])
        try validate(timing)
        #expect(timing.shots.count == 1)
        #expect(timing.activeShot(at: 0)?.id == shotID)
        #expect(timing.activeShot(at: 71)?.id == shotID)
        #expect(timing.activeShot(at: 72) == nil)
        #expect(timing.activeMoment(shotID: shotID, at: 23)?.id == "m1")
        #expect(timing.activeMoment(shotID: shotID, at: 24)?.id == "m2")
        #expect(timing.activeMoment(shotID: shotID, at: 48)?.id == "m3")
        #expect(timing.activeMoment(shotID: shotID, at: 72) == nil)
    }

    @Test func approvalNeedsPlannedMomentsButNoImage() throws {
        try validate(timing(moments: []))
        #expect(throws: ProductionPlanningError.self) {
            try validate(timing(moments: []), requireVisuals: true)
        }
        try validate(timing(moments: [moment("planned", at: 0)]), requireVisuals: true)
    }

    @Test func duplicateAndOutsideMomentsAreRejected() throws {
        for moments in [[moment("m1", at: 0), moment("m2", at: 0)],
                        [moment("m1", at: 0), moment("m2", at: 72)],
                        [moment("m1", at: 1)],
                        [moment("same", at: 0), moment("same", at: 24)]] {
            #expect(throws: ProductionPlanningError.self) { try validate(timing(moments: moments)) }
        }
    }

    @Test func everyShotWithAWrongFirstOffsetIsNamedAtOnce() throws {
        let second = "shot-00000000-0000-0000-0000-000000000002"
        func shot(_ id: String, start: Int64, first: Int64) -> StoryboardTimingV1.PlannedShot {
            .init(id: id, primaryStepID: "step-a", startTicks: start, durationTicks: 36, framing: framing(),
                moments: [moment("m-\(start)", at: first)])
        }
        func value(_ first: Int64, _ other: Int64) -> StoryboardTimingV1 {
            .init(header: header(), timebase: .init(ticksPerSecond: 24, fpsNumerator: 24), mode: .generic, rangeDurationTicks: 72,
                shots: [shot(shotID, start: 0, first: first), shot(second, start: 36, first: other)])
        }
        func violations(_ timing: StoryboardTimingV1) -> [PlanningViolationV1] {
            let action = FileDigest.sha256(of: Data(board().steps[0].action.utf8))
            return StoryboardBundleValidator.violations(storyboard: board(), causality: causality(), timing: timing,
                identity: .init(header: header(), entries: [shotID, second].map {
                    .init(shotID: $0, primaryStepID: "step-a", actionSHA256: action, introducedRevision: 1)
                }), script: script(), requireVisuals: false)
        }
        #expect(violations(value(0, 0)).isEmpty)
        let found = violations(value(12, 30)).filter { $0.field == "storyboard.moments.first" }.map(\.detail)
        #expect(found.count == 2)
        for (detail, parts) in zip(found, [["Shot 1", "m-0", "12"], ["Shot 2", "m-36", "30"]]) {
            #expect((parts + ["the first moment has offsetTicks 0"]).allSatisfy { detail.contains($0) }, "\(detail)")
        }
        // Each broken rule is listed, not only the first one.
        #expect(violations(timing(moments: [moment("m1", at: 12), moment("m2", at: 12)])).map(\.field)
            == ["storyboard.moments.first", "storyboard.moment.offset"])
    }

    @Test func aMulticamShotWithoutACameraStillNamesItsWrongTimes() {
        let timing = StoryboardTimingV1(header: header(), timebase: .init(ticksPerSecond: 24, fpsNumerator: 24), mode: .multicam, rangeDurationTicks: 72,
            shots: [.init(id: shotID, primaryStepID: "step-a", startTicks: 12, durationTicks: 36, framing: framing(), moments: [moment("m1", at: 0)])])
        let found = StoryboardBundleValidator.violations(storyboard: board(), causality: causality(), timing: timing, identity: identity(),
            script: script(), requireVisuals: false)
        #expect(found.first?.field == "storyboard.cameraID")
        #expect(found.filter { $0.field == "storyboard.multicam.interval" }.count == 2)
    }

    @Test func storyAdaptationCannotInventOrOmitTreatmentBeats() throws {
        try StoryboardValidatorV2.validate(board(), causality: causality(), script: script())
        let invalid = StoryboardCausalityV2(header: header(), bindings: [
            .init(stepID: "step-a", beatIDs: ["invented"], reason: "Unapproved cause"),
        ])
        #expect(throws: ProductionPlanningError.self) {
            try StoryboardValidatorV2.validate(board(), causality: invalid, script: script())
        }
        let missing = StoryboardCausalityV2(header: header(), bindings: [])
        #expect(throws: ProductionPlanningError.self) {
            try StoryboardValidatorV2.validate(board(), causality: missing, script: script())
        }
    }

    @Test func draftCannotSilentlyChangeApprovedSketchFraming() throws {
        let value = timing(moments: [])
        let original = framing()
        for changed in [
            StoryboardTimingV1.FramingIntent(scale: "close-up", composition: original.composition, cameraView: original.cameraView),
            .init(scale: original.scale, composition: "face", cameraView: original.cameraView),
            .init(scale: original.scale, composition: original.composition, cameraView: "front"),
        ] {
            let wrong = ShotPlanningDraftV1(header: header(), storyboardRevision: 1, shots: [
                .init(shotID: shotID, sourceMode: .generated,
                    camera: .init(framing: changed, movement: .static), obligations: []),
            ])
            #expect(throws: ProductionPlanningError.invalid("shotPlanning.sketchFraming")) {
                try ShotPlanningValidatorV1.validate(wrong, timing: value)
            }
        }
        let matching = ShotPlanningDraftV1(header: header(), storyboardRevision: 1, shots: [
            .init(shotID: shotID, sourceMode: .generated, camera: .init(framing: framing(), movement: .static), obligations: []),
        ])
        try ShotPlanningValidatorV1.validate(matching, timing: value)
    }

    @Test func importedDraftMustDeclareARealSourceOrRequiredSourceObligation() throws {
        let absent = ShotPlanningDraftV1(header: header(), storyboardRevision: 1, shots: [
            .init(shotID: shotID, sourceMode: .imported, camera: .init(framing: framing(), movement: .static), obligations: []),
        ])
        #expect(throws: ProductionPlanningError.self) {
            try ShotPlanningValidatorV1.validate(absent, timing: timing(moments: []))
        }
        let planned = ShotPlanningDraftV1(header: header(), storyboardRevision: 1, shots: [
            .init(shotID: shotID, sourceMode: .imported, sourceObligationID: "source",
                camera: .init(framing: framing(), movement: .static), obligations: [
                    .init(id: "source", kind: .sourceFootage, subject: "Performance", requirement: "Assign the recorded performance", required: true),
                ]),
        ])
        try ShotPlanningValidatorV1.validate(planned, timing: timing(moments: []))
        for obligation in [
            ShotPlanningDraftV1.Obligation(id: "source", kind: .sourceFootage, subject: "Performance", requirement: "Assign footage", required: false, allowedSkipReason: "Use another source"),
            .init(id: "source", kind: .look, subject: "Performance", requirement: "Assign footage", required: true),
            .init(id: "different", kind: .sourceFootage, subject: "Performance", requirement: "Assign footage", required: true),
        ] {
            let invalid = ShotPlanningDraftV1(header: header(), storyboardRevision: 1, shots: [
                .init(shotID: shotID, sourceMode: .imported, sourceObligationID: "source",
                    camera: .init(framing: framing(), movement: .static), obligations: [obligation]),
            ])
            #expect(throws: ProductionPlanningError.invalid("shotPlanning.sourceObligation")) {
                try ShotPlanningValidatorV1.validate(invalid, timing: timing(moments: []))
            }
        }
    }

    @Test func existingShotIdentityCannotBeReassigned() throws {
        let first = identity()
        try validate(timing(moments: []))
        let action = "The figure crosses the room"
        let revisedBoard = StoryboardV2(header: header(revision: 2), summary: "Two steps in one shot", steps: [
            .init(id: "step-a", sceneID: "scene-a", eventIDs: ["event-a"], function: .story, action: action),
            .init(id: "step-b", sceneID: "scene-a", eventIDs: ["event-a"], function: .story, action: action),
        ])
        let revisedCausality = StoryboardCausalityV2(header: header(revision: 2), bindings: [
            .init(stepID: "step-a", beatIDs: ["beat-a"], reason: "Show the crossing"),
            .init(stepID: "step-b", beatIDs: ["beat-a"], reason: "Hold the same crossing"),
        ])
        func revision(primary: String, additional: String) throws {
            let revisedTiming = StoryboardTimingV1(header: header(revision: 2),
                timebase: .init(ticksPerSecond: 24, fpsNumerator: 24), mode: .generic, rangeDurationTicks: 72,
                shots: [.init(id: shotID, primaryStepID: primary, additionalStepIDs: [additional],
                    startTicks: 0, durationTicks: 72, framing: framing(), moments: [])])
            let revisedIdentity = StoryboardIdentityV1(header: header(revision: 2), entries: [
                .init(shotID: shotID, primaryStepID: primary,
                    actionSHA256: FileDigest.sha256(of: Data(action.utf8)), introducedRevision: 1),
            ])
            try StoryboardBundleValidator.validate(storyboard: revisedBoard, causality: revisedCausality,
                timing: revisedTiming, identity: revisedIdentity, script: script(), priorIdentity: first, requireVisuals: false)
        }
        try revision(primary: "step-a", additional: "step-b")
        #expect(throws: ProductionPlanningError.invalid("storyboard.identity.reassigned")) {
            try revision(primary: "step-b", additional: "step-a")
        }
    }

    @Test func sketchProofOutsideTheProofDirectoryIsRejected() throws {
        let image = CanonicalArtifactReferenceV1(id: "sketch", role: "core.storyboard-sketch",
            path: "storyboard/sketches/namespace/spatial-view/clay.png", sha256: String(repeating: "a", count: 64))
        func withProof(_ path: String) -> StoryboardTimingV1 {
            let proof = CanonicalArtifactReferenceV1(id: "sketch-proof", role: "core.storyboard-sketch-proof",
                path: path, sha256: String(repeating: "b", count: 64))
            return timing(moments: [.init(id: "m1", offsetTicks: 0, intent: "The figure at 0", asset: .init(image: image, proof: proof))])
        }
        try validate(withProof(try StoryboardSketchProofV1.path(id: "spatial-view")))
        for path in ["storyboard/sketches/namespace/spatial-view/sketch-proof.v1.json", "storyboard/spatial-view.v1.json"] {
            #expect(throws: ProductionPlanningError.invalid("storyboard.moment.assetPaths")) { try validate(withProof(path)) }
        }
    }

    private func header(revision: Int = 1) -> PlanningArtifactHeaderV1 {
        .init(projectID: projectID, revision: revision, origin: .agentProposal, inputs: [])
    }

    private func script() -> ScriptV1 {
        .init(header: header(), summary: "A crossing", scenes: [
            .init(id: "scene-a", title: "Crossing", adaptation: "The approved crossing", events: [
                .init(id: "event-a", action: "The figure crosses the room", treatmentBeatIDs: ["beat-a"]),
            ]),
        ])
    }

    private func board(revision: Int = 1) -> StoryboardV2 {
        .init(header: header(revision: revision), summary: "One shot", steps: [
            .init(id: "step-a", sceneID: "scene-a", eventIDs: ["event-a"], function: .story, action: "The figure crosses the room"),
        ])
    }

    private func causality(revision: Int = 1) -> StoryboardCausalityV2 {
        .init(header: header(revision: revision), bindings: [.init(stepID: "step-a", beatIDs: ["beat-a"], reason: "Show the crossing")])
    }

    private func framing() -> StoryboardTimingV1.FramingIntent {
        .init(scale: "wide", composition: "Figure left, doorway right", cameraView: "eye-level front")
    }

    private func moment(_ id: String, at tick: Int64) -> StoryboardTimingV1.Moment {
        .init(id: id, offsetTicks: tick, intent: "The figure at \(tick)")
    }

    private func timing(moments: [StoryboardTimingV1.Moment], revision: Int = 1) -> StoryboardTimingV1 {
        .init(header: header(revision: revision), timebase: .init(ticksPerSecond: 24, fpsNumerator: 24),
            mode: .generic, rangeDurationTicks: 72, shots: [
                .init(id: shotID, primaryStepID: "step-a", startTicks: 0, durationTicks: 72, framing: framing(), moments: moments),
            ])
    }

    private func identity() -> StoryboardIdentityV1 {
        .init(header: header(), entries: [.init(shotID: shotID, primaryStepID: "step-a",
            actionSHA256: FileDigest.sha256(of: Data("The figure crosses the room".utf8)), introducedRevision: 1)])
    }

    private func validate(_ timing: StoryboardTimingV1, requireVisuals: Bool = false) throws {
        try StoryboardBundleValidator.validate(storyboard: board(), causality: causality(), timing: timing,
            identity: identity(), script: script(), requireVisuals: requireVisuals)
    }
}
