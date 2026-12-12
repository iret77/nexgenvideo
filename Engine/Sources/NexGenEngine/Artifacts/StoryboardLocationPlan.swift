import Foundation

public struct StoryboardLocationPlan: Codable, Sendable {
    public let ids: [String]
    enum CodingKeys: String, CodingKey { case ids = "planned_location_ids" }

    public init(ids: [String]) { self.ids = ids }

    public func validate(_ storyboard: Storyboard) throws {
        let planned = Set(ids)
        guard !planned.isEmpty, planned.count == ids.count,
              ids.allSatisfy({ !$0.isEmpty && Storyboard.normalizeHead($0) == $0 }) else {
            throw GateBlocked("Supply unique planned_location_ids as lowercase location IDs such as main_street.")
        }
        for step in storyboard.allSteps() where !planned.contains(step.settingHint) {
            throw GateBlocked("Step \(step.id) uses setting_hint ‘\(step.settingHint)’. Choose its exact location ID from \(ids.sorted().joined(separator: ", ")). Put descriptive details in the subject or notes.")
        }
    }

    public static func requireForApproval(dataRoot: URL) throws {
        guard let board = try StoryboardStore.load(dataRoot: dataRoot) else {
            throw GateBlocked("Write the Storyboard before approving it.")
        }
        if let plan = try read(dataRoot: dataRoot) {
            try plan.validate(board)
            return
        }
        let gates = try YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile)
        guard gates.get("storyboard").approved,
              board.meta.generator != "storyboard-agent@write_storyboard/2" else {
            throw GateBlocked("The Storyboard is missing planned_location_ids. Write the Storyboard with an explicit location plan and use its exact IDs in setting_hint.")
        }
    }

    public static func read(dataRoot: URL) throws -> Self? {
        struct Header: Decodable { let planned_location_ids: [String]? }
        let url = try ProjectLocalFile.resolve(PipelineLayout.storyboardCurrentFile, dataRoot: dataRoot)
        return try YAMLCoding.decode(Header.self, from: url).planned_location_ids.map(Self.init(ids:))
    }

    struct Document: Encodable {
        let schema: String
        let meta: StoryboardMeta
        let sections: [Section]
        let planned_location_ids: [String]

        init(board: Storyboard, plan: StoryboardLocationPlan) {
            schema = board.schema
            meta = board.meta
            sections = board.sections
            planned_location_ids = plan.ids
        }
    }
}

public enum StoryboardLocationMapping {
    public static let attribute = "Storyboard settings"

    // A pinned pack calls the original no-argument demand accessor inside its synchronous Bible gate.
    @TaskLocal static var gateAliases: [String: String] = [:]

    public static func withBibleGate(_ check: @Sendable (URL) throws -> Void, dataRoot: URL) throws {
        guard let board = try StoryboardStore.load(dataRoot: dataRoot), let bible = try loadBible(dataRoot: dataRoot) else {
            return try check(dataRoot)
        }
        let aliases = try resolve(board, bible: bible, plan: StoryboardLocationPlan.read(dataRoot: dataRoot))
        try $gateAliases.withValue(aliases) { try check(dataRoot) }
    }

    public static func resolve(_ board: Storyboard, bible: Bible, plan: StoryboardLocationPlan?) throws -> [String: String] {
        try plan?.validate(board)
        let demand = $gateAliases.withValue([:]) { board.locationViewDemand() }
        let locationIDs = Set(bible.locations.map(\.id))
        var aliases: [String: String] = [:]
        for location in bible.locations {
            guard let settings = location.attributes[attribute] else { continue }
            for setting in settings.components(separatedBy: "\n") {
                guard plan == nil, demand[setting] != nil, !locationIDs.contains(setting),
                      aliases.updateValue(location.id, forKey: setting) == nil else {
                    throw PhaseArtifactFailure(.locations, diagnostic: "References location \(location.id) has an invalid or repeated Storyboard setting ‘\(setting)’. Map each unmatched legacy setting to exactly one location.")
                }
            }
        }
        let missing = Set(demand.keys).subtracting(locationIDs).subtracting(aliases.keys)
        guard missing.isEmpty else {
            let action = plan == nil
                ? "Assign each setting to its References location using storyboard_settings in write_bible."
                : "Use the approved Storyboard location IDs for the References locations."
            throw PhaseArtifactFailure(.locations, diagnostic: "Missing Storyboard locations: \(missing.sorted().joined(separator: ", ")). \(action)")
        }
        var mappedDemand: [String: Set<String>] = [:]
        for (setting, views) in demand {
            mappedDemand[aliases[setting] ?? setting, default: []].formUnion(views)
        }
        for location in bible.locations {
            let missingViews = (mappedDemand[location.id] ?? []).subtracting(location.sheets.keys)
            guard missingViews.isEmpty else {
                throw PhaseArtifactFailure(.locationViews, diagnostic: "References location \(location.id) must retain every Storyboard view: \(missingViews.sorted().joined(separator: ", ")).")
            }
        }
        return aliases
    }
}
