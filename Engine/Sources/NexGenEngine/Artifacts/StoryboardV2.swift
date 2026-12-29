import Foundation

public struct StoryboardV2: Codable, Sendable, Equatable {
    public static let schemaVersion = "storyboard/v2"
    public static let currentPath = "storyboard/current.v2.yaml"

    public struct StoryStep: Codable, Sendable, Equatable {
        public let id: String
        public let sceneID: String
        public let eventIDs: [String]
        public let function: StepFunction
        public let action: String

        public init(id: String, sceneID: String, eventIDs: [String], function: StepFunction, action: String) {
            self.id = id
            self.sceneID = sceneID
            self.eventIDs = eventIDs
            self.function = function
            self.action = action
        }
    }

    public let schema: String
    public let header: PlanningArtifactHeaderV1
    public let summary: String
    public let steps: [StoryStep]

    public init(schema: String = schemaVersion, header: PlanningArtifactHeaderV1, summary: String, steps: [StoryStep]) {
        self.schema = schema
        self.header = header
        self.summary = summary
        self.steps = steps
    }

    public static func versionPath(_ revision: Int) -> String { "storyboard/v\(revision).v2.yaml" }
}

public struct StoryboardCausalityV2: Codable, Sendable, Equatable {
    public static let schemaVersion = "storyboard-causality/v2"
    public static let currentPath = "storyboard/causality-current.v2.json"

    public struct Binding: Codable, Sendable, Equatable {
        public let stepID: String
        public let beatIDs: [String]
        public let reason: String

        public init(stepID: String, beatIDs: [String], reason: String) {
            self.stepID = stepID
            self.beatIDs = beatIDs
            self.reason = reason
        }
    }

    public let schema: String
    public let header: PlanningArtifactHeaderV1
    public let bindings: [Binding]

    public init(schema: String = schemaVersion, header: PlanningArtifactHeaderV1, bindings: [Binding]) {
        self.schema = schema
        self.header = header
        self.bindings = bindings
    }

    public static func versionPath(_ revision: Int) -> String { "storyboard/causality/v\(revision).v2.json" }
}

public struct StoryboardIdentityV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "storyboard-identity/v1"
    public static let currentPath = "storyboard/identity-current.v1.json"

    public struct Entry: Codable, Sendable, Equatable {
        public let shotID: String
        public let primaryStepID: String
        public let actionSHA256: String
        public let introducedRevision: Int
        public let retiredRevision: Int?

        public init(shotID: String, primaryStepID: String, actionSHA256: String, introducedRevision: Int, retiredRevision: Int? = nil) {
            self.shotID = shotID
            self.primaryStepID = primaryStepID
            self.actionSHA256 = actionSHA256
            self.introducedRevision = introducedRevision
            self.retiredRevision = retiredRevision
        }
    }

    public let schema: String
    public let header: PlanningArtifactHeaderV1
    public let entries: [Entry]

    public init(schema: String = schemaVersion, header: PlanningArtifactHeaderV1, entries: [Entry]) {
        self.schema = schema
        self.header = header
        self.entries = entries
    }

    public static func versionPath(_ revision: Int) -> String { "storyboard/identity-v\(revision).v1.json" }
}

public enum StoryboardValidatorV2 {
    public static func validate(_ value: StoryboardV2, causality: StoryboardCausalityV2, script: ScriptV1) throws {
        var found = PlanningViolationCollector()
        collect(value, causality: causality, script: script, into: &found)
        try found.throwFirst()
    }

    static func collect(_ value: StoryboardV2, causality: StoryboardCausalityV2, script: ScriptV1, into found: inout PlanningViolationCollector) {
        found.require(value.schema == StoryboardV2.schemaVersion && causality.schema == StoryboardCausalityV2.schemaVersion,
                      "storyboard.schema", "The Storyboard or its story links have another schema version.")
        found.attempt("The Storyboard header") { try value.header.validate() }
        found.attempt("The story link header") { try causality.header.validate() }
        found.require(value.header.projectID == script.header.projectID && causality.header.projectID == value.header.projectID
            && causality.header.revision == value.header.revision, "storyboard.header", "Script, Storyboard and story links must share the project, Storyboard and links also the revision.")
        found.text(value.summary, "storyboard.summary", "summary")
        found.require(!value.steps.isEmpty, "storyboard.steps", "steps is empty; the Storyboard needs at least one step.")
        found.unique(value.steps.map(\.id), "storyboard.stepIDs", "The step IDs")
        found.unique(causality.bindings.map(\.stepID), "storyboard.causality.stepIDs", "The stepID values in bindings")
        found.unique(script.scenes.map(\.id), "script.sceneIDs", "The Script scene IDs")
        let bound = Set(causality.bindings.map(\.stepID)), known = Set(value.steps.map(\.id))
        found.require(bound == known, "storyboard.causality.coverage",
                      "Every step has exactly one binding. Without a binding: \(PlanningViolationCollector.list(known.subtracting(bound).sorted())). Bindings without a step: \(PlanningViolationCollector.list(bound.subtracting(known).sorted())).")
        let scenes = Dictionary(script.scenes.map { ($0.id, $0) }) { first, _ in first }
        let bindings = Dictionary(causality.bindings.map { ($0.stepID, $0) }) { first, _ in first }
        var coveredBeats = Set<String>()
        for step in value.steps {
            let name = "Step \(PlanningViolationCollector.quoted(step.id))"
            found.identifier(step.id, "storyboard.step.id", "\(name): id")
            found.text(step.action, "storyboard.step.action", "\(name): action")
            found.unique(step.eventIDs, "storyboard.step.eventIDs", "\(name): the event IDs")
            let field = "storyboard.step.scriptReferences"
            guard let scene = scenes[step.sceneID] else {
                found.require(false, field, "\(name): sceneID \(PlanningViolationCollector.quoted(step.sceneID)) is no scene of the approved Script.")
                continue
            }
            let foreign = Set(step.eventIDs).subtracting(scene.events.map(\.id)).sorted()
            found.require(!step.eventIDs.isEmpty, field, "\(name): eventIDs is empty; a step tells at least one Script event.")
            found.require(foreign.isEmpty, field, "\(name): scene \(PlanningViolationCollector.quoted(scene.id)) has no event \(PlanningViolationCollector.list(foreign)).")
            guard let binding = bindings[step.id] else {
                found.require(false, field, "\(name) has no binding.")
                continue
            }
            let allowed = Set(scene.events.filter { step.eventIDs.contains($0.id) }.flatMap(\.treatmentBeatIDs))
            found.unique(binding.beatIDs, "storyboard.causality.beatIDs", "\(name): the bound beat IDs")
            found.require(Set(binding.beatIDs).isSubset(of: allowed), "storyboard.causality.allowedBeats",
                          "\(name) binds \(PlanningViolationCollector.list(Set(binding.beatIDs).subtracting(allowed).sorted())); its events allow only \(PlanningViolationCollector.list(allowed.sorted())).")
            found.require(step.function != .story || !binding.beatIDs.isEmpty, "storyboard.causality.storyBeat",
                          "\(name) has function story but binds no beat; a story step binds at least one.")
            found.text(binding.reason, "storyboard.causality.reason", "\(name): the reason of its binding")
            coveredBeats.formUnion(binding.beatIDs)
        }
        let beats = Set(script.events.flatMap(\.treatmentBeatIDs))
        found.require(coveredBeats == beats, "storyboard.causality.beatCoverage",
                      "The bindings must cover every Script beat and no other. Missing: \(PlanningViolationCollector.list(beats.subtracting(coveredBeats).sorted())). Unknown: \(PlanningViolationCollector.list(coveredBeats.subtracting(beats).sorted())).")
    }
}
