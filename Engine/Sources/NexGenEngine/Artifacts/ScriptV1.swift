import Foundation

public struct ScriptV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "script/v1"
    public static let currentPath = "script/current.v1.json"

    public struct SourceAnchor: Codable, Sendable, Equatable {
        public let sourceID: String
        public let startByte: Int
        public let endByte: Int
        public let excerptSHA256: String

        public init(sourceID: String, startByte: Int, endByte: Int, excerptSHA256: String) {
            self.sourceID = sourceID
            self.startByte = startByte
            self.endByte = endByte
            self.excerptSHA256 = excerptSHA256
        }
    }

    public struct Event: Codable, Sendable, Equatable {
        public let id: String
        public let action: String
        public let dialogue: String?
        public let treatmentBeatIDs: [String]
        public let sourceAnchors: [SourceAnchor]

        public init(id: String, action: String, dialogue: String? = nil, treatmentBeatIDs: [String], sourceAnchors: [SourceAnchor] = []) {
            self.id = id
            self.action = action
            self.dialogue = dialogue
            self.treatmentBeatIDs = treatmentBeatIDs
            self.sourceAnchors = sourceAnchors
        }
    }

    public struct Scene: Codable, Sendable, Equatable {
        public let id: String
        public let title: String
        public let adaptation: String
        public let events: [Event]

        public init(id: String, title: String, adaptation: String, events: [Event]) {
            self.id = id
            self.title = title
            self.adaptation = adaptation
            self.events = events
        }
    }

    public let schema: String
    public let header: PlanningArtifactHeaderV1
    public let summary: String
    public let scenes: [Scene]

    public init(schema: String = schemaVersion, header: PlanningArtifactHeaderV1, summary: String, scenes: [Scene]) {
        self.schema = schema
        self.header = header
        self.summary = summary
        self.scenes = scenes
    }

    public static func versionPath(_ revision: Int) -> String { "script/v\(revision).v1.json" }
    public var events: [Event] { scenes.flatMap(\.events) }
}

public enum ScriptValidatorV1 {
    public static func validate(_ value: ScriptV1, treatmentBeatIDs: Set<String>, sourceBytes: [String: Data] = [:]) throws {
        try collect(value, treatmentBeatIDs: treatmentBeatIDs, sourceBytes: sourceBytes).throwFirst()
    }

    /// Every rule the Script breaks, in the order `validate` checks them.
    public static func violations(_ value: ScriptV1, treatmentBeatIDs: Set<String>, sourceBytes: [String: Data] = [:]) -> [PlanningViolationV1] {
        collect(value, treatmentBeatIDs: treatmentBeatIDs, sourceBytes: sourceBytes).violations
    }

    private static func collect(_ value: ScriptV1, treatmentBeatIDs: Set<String>, sourceBytes: [String: Data]) -> PlanningViolationCollector {
        var found = PlanningViolationCollector()
        found.require(value.schema == ScriptV1.schemaVersion, "script.schema", "The Script has another schema version.")
        found.attempt("The Script header") { try value.header.validate() }
        found.text(value.summary, "script.summary", "summary")
        found.require(!value.scenes.isEmpty && !treatmentBeatIDs.isEmpty, "script.scenes",
                      value.scenes.isEmpty ? "scenes is empty; the Script needs at least one scene." : "The approved Treatment has no beats.")
        found.unique(value.scenes.map(\.id), "script.sceneIDs", "The scene IDs")
        found.unique(value.events.map(\.id), "script.eventIDs", "The event IDs of the whole Script")
        var covered = Set<String>()
        for scene in value.scenes {
            let name = "Scene \(PlanningViolationCollector.quoted(scene.id))"
            found.identifier(scene.id, "script.scene.id", "\(name): id")
            found.text(scene.title, "script.scene.title", "\(name): title")
            found.text(scene.adaptation, "script.scene.adaptation", "\(name): adaptation")
            found.require(!scene.events.isEmpty, "script.scene.events", "\(name): events is empty; a scene needs at least one event.")
            for event in scene.events {
                let label = "\(name), event \(PlanningViolationCollector.quoted(event.id))"
                found.identifier(event.id, "script.event.id", "\(label): id")
                found.text(event.action, "script.event.action", "\(label): action")
                found.unique(event.treatmentBeatIDs, "script.event.beatIDs", "\(label): treatmentBeatIDs")
                let unknown = Set(event.treatmentBeatIDs).subtracting(treatmentBeatIDs).sorted()
                found.require(!event.treatmentBeatIDs.isEmpty, "script.event.beatCoverage", "\(label): treatmentBeatIDs is empty; every event serves at least one Treatment beat.")
                found.require(unknown.isEmpty, "script.event.beatCoverage", "\(label): \(PlanningViolationCollector.list(unknown)) is no beat of the approved Treatment.")
                covered.formUnion(event.treatmentBeatIDs)
                for anchor in event.sourceAnchors {
                    let source = "\(label), source \(PlanningViolationCollector.quoted(anchor.sourceID)) (startByte \(anchor.startByte), endByte \(anchor.endByte))"
                    found.require((try? PlanningValidation.hash(anchor.excerptSHA256, "script.source.excerptSHA256")) != nil,
                                  "script.source.excerptSHA256", "\(source): excerptSHA256 is no SHA-256 with 64 lowercase hexadecimal characters.")
                    guard let bytes = sourceBytes[anchor.sourceID], anchor.startByte >= 0,
                          anchor.endByte > anchor.startByte, anchor.endByte <= bytes.count else {
                        found.require(false, "script.source.byteRange", "\(source): the range lies in no bound source. startByte is 0 or later, endByte is after it and at most \(sourceBytes[anchor.sourceID].map { String($0.count) } ?? "the length of a known source").")
                        continue
                    }
                    let excerpt = bytes.subdata(in: anchor.startByte..<anchor.endByte)
                    found.require(value.header.inputs.contains { $0.id == anchor.sourceID && $0.sha256 == FileDigest.sha256(of: bytes) },
                                  "script.source.binding", "\(source): the source is not bound as an input with its current bytes.")
                    found.require(String(data: excerpt, encoding: .utf8) != nil, "script.source.utf8Range", "\(source): the range cuts through a UTF-8 character.")
                    found.require(FileDigest.sha256(of: excerpt) == anchor.excerptSHA256, "script.source.excerpt", "\(source): excerptSHA256 does not match the bytes of the range.")
                }
            }
        }
        found.require(covered == treatmentBeatIDs, "script.treatmentCoverage",
                      "The events must cover every Treatment beat. Missing: \(PlanningViolationCollector.list(treatmentBeatIDs.subtracting(covered).sorted())).")
        return found
    }
}
