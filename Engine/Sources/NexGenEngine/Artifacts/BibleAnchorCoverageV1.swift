import Foundation

/// Which required character, location, prop and state obligations of Shot Planning still lack an anchored Bible entity.
public enum BibleAnchorCoverageV1 {
    private struct Entity {
        let id: String
        let name: String
        let names: [[String]]
        let anchored: Bool
        var isState = false
    }

    public enum Kind: String, Sendable, Equatable {
        case character, location, prop, state
    }

    /// One required subject without an anchored Bible entity. `name` is the Bible name of the matched entity, otherwise
    /// the subject as Shot Planning wrote it.
    public struct Gap: Sendable, Equatable {
        public let subject: String
        public let name: String
        public let kind: Kind
        public let isInBible: Bool

        public init(subject: String, name: String, kind: Kind, isInBible: Bool) {
            self.subject = subject
            self.name = name
            self.kind = kind
            self.isInBible = isInBible
        }

        var line: String { subject + " (" + kind.rawValue + (isInBible ? ", no approved image)" : ", not in the Bible)") }
    }

    /// Bible approval found required subjects without an anchor; the diagnostic is agent-facing, `gaps` names them for the user.
    public struct Missing: Error, Sendable, Equatable, LocalizedError {
        public let gaps: [Gap]

        public init(gaps: [Gap]) { self.gaps = gaps }

        public var errorDescription: String? {
            "The Bible needs an anchored entry for: " + gaps.map(\.line).joined(separator: "; ")
                + ". Add the entity with a sheet or reference image under an ID or name that Shot Planning uses. A state declared in entity_states needs its own sheet."
        }
    }

    /// One line per missing anchor, in shot order and without repeats. Without a Bible every obligation is missing.
    public static func missing(bible: Bible?, draft: ShotPlanningDraftV1) -> [String] {
        gaps(bible: bible, draft: draft).map(\.line)
    }

    public static func missing(bible: Bible?, draft: ShotPlanningDraftV1, states: [BibleEntityStateV1]) -> [String] {
        gaps(bible: bible, draft: draft, states: states).map(\.line)
    }

    /// The missing anchors in shot order and without repeats.
    public static func gaps(bible: Bible?, draft: ShotPlanningDraftV1) -> [Gap] {
        gaps(bible: bible, draft: draft, states: [])
    }

    /// A declared state counts only with its own sheet, as continuity requires it before a generation.
    public static func gaps(bible: Bible?, draft: ShotPlanningDraftV1, states: [BibleEntityStateV1]) -> [Gap] {
        let declared = Set(states.map(\.stateID))
        func entity(_ id: String, _ name: String, _ sheets: [String: String], _ references: [String]) -> Entity {
            var value = Self.entity(id, name, sheets, declared.contains(id) ? [] : references)
            value.isState = declared.contains(id)
            return value
        }
        let people = (bible?.characters ?? []).map { entity($0.id, $0.name, $0.sheets, $0.referenceImages) }
            + (bible?.ensembles ?? []).map { entity($0.id, $0.name, $0.sheets, $0.referenceImages) }
        let props = (bible?.props ?? []).map { entity($0.id, $0.name, $0.sheets, $0.referenceImages) }
        let locations = (bible?.locations ?? []).map { entity($0.id, $0.name, $0.sheets, $0.referenceImages) }
        var seen = Set<String>()
        var result: [Gap] = []
        for obligation in draft.shots.flatMap(\.obligations) where obligation.required {
            guard let kind = Self.kind(of: obligation) else { continue }
            let candidates: [Entity]
            switch kind {
            case .character: candidates = people
            case .location: candidates = locations
            case .prop: candidates = props
            case .state: candidates = people + props + locations
            }
            let matches = named(obligation.subject, in: candidates)
            guard !matches.contains(where: \.anchored) else { continue }
            let gap = Gap(subject: obligation.subject, name: matches.first?.name ?? obligation.subject,
                          kind: matches.first?.isState == true ? .state : kind, isInBible: !matches.isEmpty)
            if seen.insert(gap.line).inserted { result.append(gap) }
        }
        return result
    }

    public static func requireCovered(bible: Bible, draft: ShotPlanningDraftV1) throws {
        try requireCovered(bible: bible, draft: draft, states: [])
    }

    public static func requireCovered(bible: Bible, draft: ShotPlanningDraftV1, states: [BibleEntityStateV1]) throws {
        let open = gaps(bible: bible, draft: draft, states: states)
        guard open.isEmpty else { throw Missing(gaps: open) }
    }

    /// The obligations that name this entity, in shot order. `kind` is the entity's own kind; a state obligation can name any.
    public static func obligations(namingID id: String, name: String, kind: Kind,
                                   in draft: ShotPlanningDraftV1) -> [(shotID: String, obligation: ShotPlanningDraftV1.Obligation)] {
        let target = entity(id, name, [:], [])
        var result: [(shotID: String, obligation: ShotPlanningDraftV1.Obligation)] = []
        for shot in draft.shots {
            for obligation in shot.obligations {
                guard let asked = Self.kind(of: obligation), asked == kind || asked == .state,
                      !named(obligation.subject, in: [target]).isEmpty else { continue }
                result.append((shotID: shot.shotID, obligation: obligation))
            }
        }
        return result
    }

    private static func kind(of obligation: ShotPlanningDraftV1.Obligation) -> Kind? {
        switch obligation.kind {
        case .characterIdentity: return .character
        case .locationAppearance: return .location
        case .prop: return .prop
        case .stateVariant: return .state
        case .look, .geometry, .sourceFootage: return nil
        }
    }

    /// An exact ID wins, then an exact name, then the longest name inside a phrase. A single word such as `old_lamp` names only
    /// that entity, never the shorter `lamp`.
    private static func named(_ text: String, in candidates: [Entity]) -> [Entity] {
        if let entity = candidates.first(where: { $0.id == text }) { return [entity] }
        let subject = ProductionSheetOrderGateV1.tokens(text)
        let exact = candidates.filter { $0.names.contains(subject) }
        guard exact.isEmpty, text.contains(where: \.isWhitespace) else { return exact }
        let lengths = candidates.map { entity in
            entity.names.filter { ProductionSheetOrderGateV1.contains(subject, run: $0) }.map(\.count).max() ?? 0
        }
        guard let longest = lengths.max(), longest > 0 else { return [] }
        return zip(candidates, lengths).filter { $0.1 == longest }.map { $0.0 }
    }

    private static func entity(_ id: String, _ name: String, _ sheets: [String: String], _ references: [String]) -> Entity {
        Entity(id: id, name: name, names: [id, name].map(ProductionSheetOrderGateV1.tokens).filter { !$0.isEmpty },
               anchored: !sheets.isEmpty || !references.isEmpty)
    }
}
