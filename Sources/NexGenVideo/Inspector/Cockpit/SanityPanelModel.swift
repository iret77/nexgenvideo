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

    /// The count of rules, e.g. "1 problem, 2 notes": only an error is a problem. Empty when clean.
    var summary: String {
        let problems = rules.filter { $0.code.level == .error }.count, notes = rules.count - problems
        var parts: [String] = []
        if problems > 0 { parts.append(problems == 1 ? String(localized: "1 problem") : String(localized: "\(problems) problems")) }
        if notes > 0 { parts.append(notes == 1 ? String(localized: "1 note") : String(localized: "\(notes) notes")) }
        return parts.joined(separator: ", ")
    }

    /// The picture the Shot List shows for every shot.
    func pictures(home: URL, framesApproved: Bool) async -> [String: ProductionShotPicture] {
        await Task.detached(priority: .userInitiated) { [shotIDs] () -> [String: ProductionShotPicture] in
            do {
                guard let root = DataRootResolver.dataRoot(of: home),
                      let snapshot = try ProductionPlanPresentation.load(dataRoot: root) else { return [:] }
                return ProductionPlanPresentation.pictures(snapshot, framesApproved: framesApproved, dataRoot: root)
            } catch {
                let problem = ProductionShotPicture.unavailable(error.localizedDescription)
                return Dictionary(shotIDs.map { ($0, problem) }, uniquingKeysWith: { first, _ in first })
            }
        }.value
    }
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
    /// That shot's place in the plan.
    let shotNumber: Int?
    let messages: [String]

    var id: SanityFindingCodeV1 { code }

    init(code: SanityFindingCodeV1, findings: [SanityFinding], shotIDs: [String]) {
        let concerned = Set(findings.flatMap { [$0.shotId].compactMap { $0 } + $0.relatedShotIds })
        self.code = code
        line = code.line(shotNumbers: shotIDs.indices.filter { concerned.contains(shotIDs[$0]) }.map { $0 + 1 })
        let first = findings.lazy.compactMap(\.shotId).first
        shotID = first
        shotNumber = first.flatMap { shotIDs.firstIndex(of: $0) }.map { $0 + 1 }
        messages = findings.map(\.message)
    }
}
