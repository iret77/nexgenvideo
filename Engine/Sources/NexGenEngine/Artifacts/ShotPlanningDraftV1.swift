import Foundation

public struct ShotPlanningDraftV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "shot-planning-draft/v1"
    public static let currentPath = "shot-planning/current.v1.json"

    public struct Obligation: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            case characterIdentity, locationAppearance, prop, look, geometry, sourceFootage, stateVariant
        }

        public let id: String
        public let kind: Kind
        public let subject: String
        public let requirement: String
        public let required: Bool
        public let allowedSkipReason: String?

        public init(id: String, kind: Kind, subject: String, requirement: String, required: Bool, allowedSkipReason: String? = nil) {
            self.id = id
            self.kind = kind
            self.subject = subject
            self.requirement = requirement
            self.required = required
            self.allowedSkipReason = allowedSkipReason
        }
    }

    public struct CameraIntent: Codable, Sendable, Equatable {
        public let framing: StoryboardTimingV1.FramingIntent
        public let movement: CameraMovement
        public let movementDetail: String?
        public let blocking: [String]
        public let sceneReference: CanonicalArtifactReferenceV1?
        public let spatialState: CanonicalArtifactReferenceV1?
        public let spatialCameraID: String?
        public let spatialDerivation: CanonicalArtifactReferenceV1?
        public let blockingReference: CanonicalArtifactReferenceV1?

        public init(framing: StoryboardTimingV1.FramingIntent, movement: CameraMovement,
                    movementDetail: String? = nil, blocking: [String] = [], sceneReference: CanonicalArtifactReferenceV1? = nil,
                    spatialState: CanonicalArtifactReferenceV1? = nil, spatialCameraID: String? = nil,
                    spatialDerivation: CanonicalArtifactReferenceV1? = nil, blockingReference: CanonicalArtifactReferenceV1? = nil) {
            self.framing = framing
            self.movement = movement
            self.movementDetail = movementDetail
            self.blocking = blocking
            self.sceneReference = sceneReference
            self.spatialState = spatialState
            self.spatialCameraID = spatialCameraID
            self.spatialDerivation = spatialDerivation
            self.blockingReference = blockingReference
        }
    }

    public struct ShotIntent: Codable, Sendable, Equatable {
        public enum ChainKind: String, Codable, Sendable { case none, frameContinuation, nativeExtension }

        public let shotID: String
        public let sourceMode: SourceMode
        public let source: CanonicalArtifactReferenceV1?
        public let sourceObligationID: String?
        public let camera: CameraIntent
        public let obligations: [Obligation]
        public let chainKind: ChainKind
        public let predecessorShotID: String?
        public let narrativeBeat: NarrativeBeat?
        public let sourceInputRange: SourceFootageRangeV1?

        public init(shotID: String, sourceMode: SourceMode, source: CanonicalArtifactReferenceV1? = nil,
                    sourceObligationID: String? = nil, camera: CameraIntent, obligations: [Obligation],
                    chainKind: ChainKind = .none, predecessorShotID: String? = nil, narrativeBeat: NarrativeBeat? = nil,
                    sourceInputRange: SourceFootageRangeV1? = nil) {
            self.shotID = shotID
            self.sourceMode = sourceMode
            self.source = source
            self.sourceObligationID = sourceObligationID
            self.camera = camera
            self.obligations = obligations
            self.chainKind = chainKind
            self.predecessorShotID = predecessorShotID
            self.narrativeBeat = narrativeBeat
            self.sourceInputRange = sourceInputRange
        }
    }

    public let schema: String
    public let header: PlanningArtifactHeaderV1
    public let storyboardRevision: Int
    public let shots: [ShotIntent]

    public init(schema: String = schemaVersion, header: PlanningArtifactHeaderV1, storyboardRevision: Int, shots: [ShotIntent]) {
        self.schema = schema
        self.header = header
        self.storyboardRevision = storyboardRevision
        self.shots = shots
    }

    public static func versionPath(_ revision: Int) -> String { "shot-planning/v\(revision).v1.json" }
}

public enum ShotPlanningValidatorV1 {
    public static func validate(_ value: ShotPlanningDraftV1, timing: StoryboardTimingV1) throws {
        try validate(value, timing: timing, approval: false)
    }

    public static func validate(_ value: ShotPlanningDraftV1, timing: StoryboardTimingV1, approval: Bool) throws {
        try collect(value, timing: timing, approval: approval).throwFirst()
    }

    /// Every rule the draft breaks, in the order `validate` checks them.
    public static func violations(_ value: ShotPlanningDraftV1, timing: StoryboardTimingV1, approval: Bool = false) -> [PlanningViolationV1] {
        collect(value, timing: timing, approval: approval).violations
    }

    private static func collect(_ value: ShotPlanningDraftV1, timing: StoryboardTimingV1, approval: Bool) -> PlanningViolationCollector {
        var found = PlanningViolationCollector()
        func isInput(_ reference: CanonicalArtifactReferenceV1) -> Bool {
            value.header.inputs.contains { $0.path == reference.path && $0.sha256 == reference.sha256 }
        }
        found.require(value.schema == ShotPlanningDraftV1.schemaVersion, "shotPlanning.schema", "Shot Planning has another schema version.")
        found.attempt("The Shot Planning header") { try value.header.validate() }
        found.require(value.header.projectID == timing.header.projectID && value.storyboardRevision == timing.header.revision,
                      "shotPlanning.storyboardBinding", "Shot Planning belongs to Storyboard revision \(value.storyboardRevision); the current one is \(timing.header.revision).")
        found.unique(value.shots.map(\.shotID), "shotPlanning.shotIDs", "The shotID values")
        found.unique(timing.shots.map(\.id), "storyboard.shotIDs", "The Storyboard shot IDs")
        let expected = timing.shots.map(\.id), received = value.shots.map(\.shotID)
        found.require(received == expected, "shotPlanning.shotCoverage",
                      "shots must list every Storyboard shot once in Storyboard order. Missing: \(PlanningViolationCollector.list(expected.filter { !received.contains($0) })). Unknown: \(PlanningViolationCollector.list(received.filter { !expected.contains($0) })). Order: \(PlanningViolationCollector.list(expected)).")
        let known = Dictionary(timing.shots.map { ($0.id, $0) }) { first, _ in first }
        let intents = Dictionary(value.shots.map { ($0.shotID, $0) }) { first, _ in first }
        for shot in value.shots {
            let name = "Shot \(PlanningViolationCollector.quoted(shot.shotID))"
            found.attempt(name) { try PlanningValidation.shotID(shot.shotID) }
            if let planned = known[shot.shotID] {
                func line(_ framing: StoryboardTimingV1.FramingIntent) -> String {
                    PlanningViolationCollector.list([framing.scale, framing.composition, framing.cameraView])
                }
                found.require(shot.camera.framing == planned.framing, "shotPlanning.sketchFraming",
                              "\(name): camera.framing is \(line(shot.camera.framing)); it repeats the Storyboard framing \(line(planned.framing)) exactly.")
            } else {
                found.require(false, "shotPlanning.sketchFraming", "\(name): the Storyboard has no framing for this shot.")
            }
            if shot.camera.movement == .other {
                found.text(shot.camera.movementDetail, "shotPlanning.camera.movementDetail", "\(name): camera.movement is other, and camera.movementDetail")
            }
            for (index, blocking) in shot.camera.blocking.enumerated() {
                found.text(blocking, "shotPlanning.camera.blocking", "\(name): camera.blocking entry \(index + 1)")
            }
            if let scene = shot.camera.sceneReference { found.reference(scene, "\(name): camera.sceneReference") }
            found.require((shot.camera.spatialState == nil) == (shot.camera.spatialCameraID == nil), "shotPlanning.spatialStatePair",
                          "\(name): camera.spatialState and camera.spatialCameraID belong together; one of them is missing.")
            if let state = shot.camera.spatialState, let cameraID = shot.camera.spatialCameraID {
                found.reference(state, "\(name): camera.spatialState")
                found.identifier(cameraID, "shotPlanning.spatialCameraID", "\(name): camera.spatialCameraID")
                found.require(shot.camera.sceneReference != nil && isInput(state), "shotPlanning.spatialStateBinding",
                              "\(name): camera.spatialState needs camera.sceneReference and must be bound as an input.")
                if let scene = shot.camera.sceneReference {
                    found.require(isInput(scene), "shotPlanning.spatialSceneBinding", "\(name): camera.sceneReference is not bound as an input.")
                }
            }
            if let derivation = shot.camera.spatialDerivation {
                found.reference(derivation, "\(name): camera.spatialDerivation")
                found.require(shot.camera.spatialState != nil && shot.camera.spatialCameraID != nil && shot.camera.sceneReference != nil && isInput(derivation),
                              "shotPlanning.spatialDerivationBinding", "\(name): camera.spatialDerivation needs spatialState, spatialCameraID and sceneReference and must be bound as an input.")
            }
            if let blockout = shot.camera.blockingReference {
                found.reference(blockout, "\(name): camera.blockingReference")
                found.require(shot.camera.spatialState != nil && shot.camera.sceneReference != nil && shot.camera.spatialCameraID != nil && isInput(blockout),
                              "shotPlanning.blockingReferenceBinding", "\(name): camera.blockingReference needs spatialState, spatialCameraID and sceneReference and must be bound as an input.")
            }
            found.unique(shot.obligations.map(\.id), "shotPlanning.obligationIDs", "\(name): the obligation IDs")
            for obligation in shot.obligations {
                let label = "\(name), obligation \(PlanningViolationCollector.quoted(obligation.id))"
                found.identifier(obligation.id, "shotPlanning.obligation.id", "\(label): id")
                found.text(obligation.subject, "shotPlanning.obligation.subject", "\(label): subject")
                found.text(obligation.requirement, "shotPlanning.obligation.requirement", "\(label): requirement")
                if obligation.required {
                    found.require(obligation.allowedSkipReason == nil, "shotPlanning.obligation.requiredSkip",
                                  "\(label) is required but has allowedSkipReason \(PlanningViolationCollector.quoted(obligation.allowedSkipReason ?? "")); leave it out, or set required to false.")
                } else {
                    found.text(obligation.allowedSkipReason, "shotPlanning.obligation.skipAlternative", "\(label) is optional, and allowedSkipReason")
                }
            }
            if let source = shot.source {
                found.reference(source, "\(name): source")
                found.require(isInput(source), "shotPlanning.sourceBinding", "\(name): source is not bound as an input.")
            }
            if let range = shot.sourceInputRange {
                found.attempt("\(name): sourceInputRange") { try range.validate() }
                found.require(shot.sourceMode != .generated && range.source == shot.source, "shotPlanning.sourceInputRange",
                              "\(name): sourceInputRange belongs to a shot with its own footage and names the same source.")
            }
            if approval, shot.source != nil {
                if let range = shot.sourceInputRange {
                    if shot.sourceMode == .imported {
                        found.require(range.timebase.representsSameTime(range.durationTicks, as: known[shot.shotID]?.durationTicks ?? 0, timebase: timing.timebase),
                                      "shotPlanning.importedRangeMustMatchShotDuration", "\(name): the selected footage lasts \(range.durationTicks) ticks; it must last exactly as long as the shot.")
                    }
                } else {
                    found.require(false, "shotPlanning.nativeSourceRangeRequired", "\(name): no range of its footage is selected.")
                }
            }
            let sourceObligations = shot.obligations.filter { $0.kind == .sourceFootage }
            if shot.sourceMode == .generated {
                found.require(shot.source == nil && shot.sourceObligationID == nil && sourceObligations.allSatisfy { !$0.required }, "shotPlanning.generatedSource",
                              "\(name): sourceMode is generated, so it has no source, no sourceObligationID and no required sourceFootage obligation.")
            } else {
                found.require(shot.chainKind == .none && shot.predecessorShotID == nil, "shotPlanning.sourceChain",
                              "\(name): sourceMode is \(shot.sourceMode.rawValue), so chainKind is none and predecessorShotID is left out.")
                found.require((shot.source == nil) != (shot.sourceObligationID == nil), "shotPlanning.sourceChoice",
                              "\(name): sourceMode is \(shot.sourceMode.rawValue), so it has either source or sourceObligationID, not both or neither.")
                if let requirement = shot.sourceObligationID {
                    found.require(sourceObligations.contains { $0.id == requirement && $0.required }, "shotPlanning.sourceObligation",
                                  "\(name): sourceObligationID \(PlanningViolationCollector.quoted(requirement)) names no required sourceFootage obligation of this shot.")
                }
            }
            if shot.chainKind == .none {
                found.require(shot.predecessorShotID == nil, "shotPlanning.noChain", "\(name): chainKind is none, so predecessorShotID is left out.")
            } else if let predecessor = shot.predecessorShotID, predecessor != shot.shotID, let earlier = intents[predecessor] {
                found.require(shot.sourceMode == .generated && earlier.sourceMode == .generated, "shotPlanning.chainSourceMode",
                              "\(name): only generated shots can continue one another.")
            } else {
                found.require(false, "shotPlanning.predecessor", "\(name): chainKind is \(shot.chainKind.rawValue), so predecessorShotID names another shot of this plan; received \(PlanningViolationCollector.quoted(shot.predecessorShotID ?? "")).")
            }
        }
        for shot in value.shots {
            var visited = Set<String>()
            var cursor: String? = shot.shotID
            while let id = cursor {
                guard visited.insert(id).inserted else {
                    found.require(false, "shotPlanning.chainCycle", "Shot \(PlanningViolationCollector.quoted(shot.shotID)): its predecessors lead back to \(PlanningViolationCollector.quoted(id)); a chain has a first shot.")
                    break
                }
                cursor = intents[id]?.predecessorShotID
            }
        }
        return found
    }
}
