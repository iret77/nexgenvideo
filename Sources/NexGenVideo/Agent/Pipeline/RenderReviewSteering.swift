import Foundation
import NexGenEngine

/// The steering the Render Review compiles the planned shots with; every other compile of such a shot reads it here.
struct RenderReviewSteering: Codable, Sendable, Equatable {
    static let path = "render-review/steering.v1.json"

    private(set) var shots: [String: [PromptSteeringV1]] = [:]

    static func load(dataRoot: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else { return .init() }
        return try PlanningWriterIO.read(Self.self, at: path, dataRoot: dataRoot)
    }

    /// The steering of a shot, without axes its current plan no longer states.
    static func current(_ shot: ExecutionShotV1, dataRoot: URL) throws -> [PromptSteeringV1] {
        try load(dataRoot: dataRoot).shots[shot.id, default: []].filter { states($0.axis, shot) }
    }

    /// Replaces the steering of the given shots, an empty list removes it; the other shots keep theirs.
    func renewed(_ changes: [String: [PromptSteeringV1]], shots planned: [ExecutionShotV1]) throws -> Self {
        var result = self
        for (shotID, steering) in changes {
            guard let shot = planned.first(where: { $0.id == shotID }),
                  ShotDeliveryModeResolverV1.resolve(shot) == .providerVideo else {
                throw ToolError("steering: the current Shot List has no generated video shot \(shotID).")
            }
            if let missing = steering.first(where: { !Self.states($0.axis, shot) }) {
                throw ToolError("steering: the plan of shot \(shotID) has no \(missing.axis.rawValue) to state. Leave this axis out, or rewind the Shot List and plan it.")
            }
            result.shots[shotID] = steering.isEmpty ? nil : try PromptSteeringV1.canonical(steering)
        }
        return result
    }

    func write(access: PipelinePlanningWriteAccess) throws {
        guard access.phase == "render_review" else { throw GateBlocked("Steering is set in Render Review.") }
        try access.publishSupporting([(Self.path, PlanningWriterIO.json(self))]) {}
    }

    private static func states(_ axis: PromptSteeringAxisV1, _ shot: ExecutionShotV1) -> Bool {
        switch axis {
        case .camera: true
        case .continuityLocks: !shot.continuityLocks.isEmpty
        case .matchActionCue: shot.transitionIntent != nil
        case .rescueCut: shot.rescue != nil
        }
    }
}
