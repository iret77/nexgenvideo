import Foundation
import NexGenEngine

/// The Script events a Storyboard revision leaves out, each with its reason.
struct StoryboardUnusedEventsV1: Codable, Sendable, Equatable {
    struct Entry: Codable, Sendable, Equatable {
        let eventID: String
        let reason: String
    }

    static let schemaVersion = "storyboard-unused-events/v1"
    static let artifactRole = "core.storyboard-unused-events"
    static let nativeReason = "Taken out by the user in the Storyboard."

    let schema: String
    let projectID: String
    let revision: Int
    let script: CanonicalArtifactReferenceV1
    let storyboard: CanonicalArtifactReferenceV1
    let events: [Entry]

    static func versionPath(_ revision: Int) -> String { "storyboard/unused-events-v\(revision).v1.json" }

    static func read(_ timing: StoryboardTimingV1, dataRoot: URL) throws -> StoryboardUnusedEventsV1? {
        guard let reference = timing.header.inputs.first(where: { $0.role == artifactRole }) else { return nil }
        _ = try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot)
        let value = try PlanningWriterIO.read(StoryboardUnusedEventsV1.self, at: reference.path, dataRoot: dataRoot)
        guard value.schema == schemaVersion, value.projectID == timing.header.projectID, value.revision == timing.header.revision,
              reference.path == versionPath(value.revision), timing.header.inputs.contains(value.script),
              timing.header.inputs.contains(value.storyboard) else {
            throw GateBlocked("The reasons for unused Script events belong to another Storyboard version.")
        }
        return value
    }

    /// The line every Storyboard approval shows.
    static func approvalLine(dataRoot: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(StoryboardTimingV1.currentPath).path) else { return nil }
        let timing = try PlanningWriterIO.read(StoryboardTimingV1.self, at: StoryboardTimingV1.currentPath, dataRoot: dataRoot)
        guard let value = try read(timing, dataRoot: dataRoot) else { return nil }
        let script = try PlanningWriterIO.read(ScriptV1.self, at: value.script.path, dataRoot: dataRoot)
        let actions = Dictionary(script.events.map { ($0.id, $0.action) }, uniquingKeysWith: { first, _ in first })
        return "Not shown from the Script: " + value.events.map { "\(actions[$0.eventID] ?? $0.eventID) (\($0.reason))" }.joined(separator: "; ")
    }

    /// The file a new revision publishes. Reasons stay valid while the Script does; the user's native edit is its own reason.
    static func file(supplied: [Entry]?, script: ScriptV1, board: StoryboardV2, scriptReference: CanonicalArtifactReferenceV1,
                     boardReference: CanonicalArtifactReferenceV1, previousTiming: StoryboardTimingV1?, dataRoot: URL)
        throws -> (file: (path: String, bytes: Data), reference: CanonicalArtifactReferenceV1)? {
        let used = Set(board.steps.flatMap(\.eventIDs))
        let unused = script.events.map(\.id).filter { !used.contains($0) }
        var reasons: [String: String] = [:]
        if let previous = try previousTiming.flatMap({ try read($0, dataRoot: dataRoot) }), previous.script == scriptReference {
            for entry in previous.events { reasons[entry.eventID] = entry.reason }
        }
        guard Set((supplied ?? []).map(\.eventID)).count == supplied?.count ?? 0 else {
            throw GateBlocked("unusedEvents names an event twice. Give each one reason.")
        }
        for entry in supplied ?? [] {
            guard unused.contains(entry.eventID) else {
                throw GateBlocked("unusedEvents names \(entry.eventID), which a step uses or the Script does not contain.")
            }
            guard !entry.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw GateBlocked("unusedEvents gives no reason for \(entry.eventID).")
            }
            reasons[entry.eventID] = entry.reason
        }
        let open = unused.filter { reasons[$0] == nil }
        guard open.isEmpty || board.header.origin == .userRevision else {
            throw GateBlocked("No Storyboard step uses these Script events: \(open.joined(separator: ", ")). "
                + "Use each in a step, or name it with one reason in proposal.unusedEvents.")
        }
        let events = unused.map { Entry(eventID: $0, reason: reasons[$0] ?? nativeReason) }
        guard !events.isEmpty else { return nil }
        let value = StoryboardUnusedEventsV1(schema: schemaVersion, projectID: board.header.projectID, revision: board.header.revision,
            script: scriptReference, storyboard: boardReference, events: events)
        let path = versionPath(value.revision), bytes = try PlanningWriterIO.json(value)
        return ((path, bytes), PlanningWriterIO.reference(path, id: "storyboard.unused-events", role: artifactRole, bytes: bytes))
    }
}
