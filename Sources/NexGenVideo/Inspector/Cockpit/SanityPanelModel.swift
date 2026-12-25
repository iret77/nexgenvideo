import Foundation
import NexGenEngine

// Mirrors `NativeCockpitReader.sanityJSON`. CockpitDataService.sanity maps "no shotlist" to `.success(nil)`,
// so this model only ever decodes a real report.

struct SanityData: Decodable, Sendable, Equatable {
    /// Plan order; the position is the shot number.
    let shotIDs: [String]
    let findings: [SanityFinding]

    private enum CodingKeys: String, CodingKey {
        case findings
        case shotIDs = "shot_ids"
    }

    /// One entry per rule, errors first.
    var rules: [SanityRule] {
        let groups = Dictionary(grouping: findings, by: \.code)
        var seen: Set<SanityFindingCodeV1> = []
        let codes = findings.map(\.code).filter { seen.insert($0).inserted }
        return [Level.error, .warn, .info].flatMap { level in
            codes.filter { $0.level == level }.map { SanityRule(code: $0, findings: groups[$0] ?? [], shotIDs: shotIDs) }
        }
    }

    /// A terse count-by-level summary of the rules, e.g. "2 errors · 3 warnings". Empty when clean.
    var summary: String {
        [(Level.error, "error"), (.warn, "warning"), (.info, "note")].compactMap { level, name in
            let count = rules.filter { $0.code.level == level }.count
            return count == 0 ? nil : "\(count) \(name)\(count == 1 ? "" : "s")"
        }.joined(separator: " · ")
    }

    /// The most severe level reported; nil when nothing at all was flagged.
    var worstLevel: Level? { rules.first?.code.level }
}

struct SanityFinding: Decodable, Sendable, Equatable {
    let code: SanityFindingCodeV1
    let shotId: String?
    let relatedShotIds: [String]
    /// The full text of the check, as the agent reads it.
    let message: String

    private enum CodingKeys: String, CodingKey {
        case code, message
        case shotId = "shot_id"
        case relatedShotIds = "related_shot_ids"
    }
}

/// Everything one rule found, as the panel shows it.
struct SanityRule: Identifiable, Equatable {
    let code: SanityFindingCodeV1
    let line: String
    /// The first shot the rule concerns; opening the row inspects it.
    let shotID: String?
    let messages: [String]

    var id: SanityFindingCodeV1 { code }

    init(code: SanityFindingCodeV1, findings: [SanityFinding], shotIDs: [String]) {
        let concerned = Set(findings.flatMap { [$0.shotId].compactMap { $0 } + $0.relatedShotIds })
        self.code = code
        line = code.line(shotNumbers: shotIDs.indices.filter { concerned.contains(shotIDs[$0]) }.map { $0 + 1 })
        shotID = findings.lazy.compactMap(\.shotId).first
        messages = findings.map(\.message)
    }
}
