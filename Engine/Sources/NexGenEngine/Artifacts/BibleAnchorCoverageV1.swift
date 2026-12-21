import Foundation

/// Which required character, location, prop and state obligations of Shot Planning still lack an anchored Bible entity.
public enum BibleAnchorCoverageV1 {
    private struct Entity {
        let names: [[String]]
        let anchored: Bool
    }

    /// One line per missing anchor, in shot order and without repeats. Without a Bible every obligation is missing.
    public static func missing(bible: Bible?, draft: ShotPlanningDraftV1) -> [String] {
        let people = (bible?.characters ?? []).map { entity($0.id, $0.name, $0.sheets, $0.referenceImages) }
            + (bible?.ensembles ?? []).map { entity($0.id, $0.name, $0.sheets, $0.referenceImages) }
        let props = (bible?.props ?? []).map { entity($0.id, $0.name, $0.sheets, $0.referenceImages) }
        let locations = (bible?.locations ?? []).map { entity($0.id, $0.name, $0.sheets, $0.referenceImages) }
        var seen = Set<String>()
        var result: [String] = []
        for obligation in draft.shots.flatMap(\.obligations) where obligation.required {
            let candidates: [Entity]
            let label: String
            switch obligation.kind {
            case .characterIdentity: (candidates, label) = (people, "character")
            case .locationAppearance: (candidates, label) = (locations, "location")
            case .prop: (candidates, label) = (props, "prop")
            case .stateVariant: (candidates, label) = (people + props + locations, "state")
            case .look, .geometry, .sourceFootage: continue
            }
            let subject = ProductionSheetOrderGateV1.tokens(obligation.subject)
            let matches = candidates.filter { entity in
                entity.names.contains { ProductionSheetOrderGateV1.contains(subject, run: $0) }
            }
            guard !matches.contains(where: \.anchored) else { continue }
            let line = obligation.subject + " (" + label + (matches.isEmpty ? ", not in the Bible)" : ", no approved image)")
            if seen.insert(line).inserted { result.append(line) }
        }
        return result
    }

    public static func requireCovered(bible: Bible, draft: ShotPlanningDraftV1) throws {
        let open = Self.missing(bible: bible, draft: draft)
        guard open.isEmpty else {
            throw PhaseArtifactFailure(.document, diagnostic: "The Bible needs an anchored entry for: " + open.joined(separator: "; ")
                + ". Add the entity with a sheet or reference image under an ID or name that Shot Planning uses.")
        }
    }

    private static func entity(_ id: String, _ name: String, _ sheets: [String: String], _ references: [String]) -> Entity {
        Entity(names: [id, name].map(ProductionSheetOrderGateV1.tokens).filter { !$0.isEmpty },
               anchored: !sheets.isEmpty || !references.isEmpty)
    }
}
