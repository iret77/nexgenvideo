import Foundation
import NexGenEngine

// The shots of the production plan as `NativeCockpitReader.shotlistJSON` serves them, a summary for the inspector and
// the object graph.

struct ShotlistData: Decodable, Sendable, Equatable {
    var schema: String
    var project: String
    var mode: String
    var generated: String
    var shots: [ShotSummary]

    enum CodingKeys: String, CodingKey {
        case schema, project, mode, generated, shots
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(String.self, forKey: .schema) ?? ""
        project = try c.decodeIfPresent(String.self, forKey: .project) ?? ""
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? ""
        generated = try c.decodeIfPresent(String.self, forKey: .generated) ?? ""
        shots = try c.decodeIfPresent([ShotSummary].self, forKey: .shots) ?? []
    }
}

/// A read-only, summary view of one shot — just what the cockpit list renders.
struct ShotSummary: Decodable, Sendable, Equatable, Identifiable {
    var id: String
    var durationS: Double
    var sourceMode: String
    var description: String
    var framing: String?
    var entityRefs: [BibleEntityRef]

    enum CodingKeys: String, CodingKey {
        case id, description, framing
        case sourceMode = "source_mode"
        case durationS = "duration_s"
        case entityRefs = "entity_refs"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        durationS = try c.decodeIfPresent(Double.self, forKey: .durationS) ?? 0
        sourceMode = try c.decodeIfPresent(String.self, forKey: .sourceMode) ?? "generated"
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        framing = try c.decodeIfPresent(String.self, forKey: .framing)
        entityRefs = try c.decodeIfPresent([BibleEntityRef].self, forKey: .entityRefs) ?? []
    }

    /// The parsed source mode, defaulting to generated for any unknown/absent raw value.
    var sourceModeTag: SourceModeTag { SourceModeTag(raw: sourceMode) }
}

/// How a shot is sourced, with the raw values of the engine's `SourceMode`. Labels the shot inspector's Source row.
enum SourceModeTag: String, CaseIterable {
    case generated
    case imported
    case aiEnhanced = "ai_enhanced"

    init(raw: String) { self = SourceModeTag(rawValue: raw) ?? .generated }

    var label: String {
        switch self {
        case .generated: "Generated"
        case .imported: "Imported"
        case .aiEnhanced: "Enhanced"
        }
    }
}
