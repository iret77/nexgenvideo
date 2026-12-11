import Foundation

/// A multi-view sheet that a Bible write orders for an element appearing in fewer than two planned shots.
public struct ProductionSheetOrderViolationV1: Codable, Sendable, Equatable {
    public let entityID: String
    /// Every view the element's sheet holds after the write.
    public let views: [String]
    /// The planned shots the element appears in.
    public let shotIDs: [String]

    public init(entityID: String, views: [String], shotIDs: [String]) {
        self.entityID = entityID
        self.views = views
        self.shotIDs = shotIDs
    }

    public var message: String {
        let place = shotIDs.isEmpty ? "no planned shot" : "only shot " + shotIDs.joined(separator: ", ")
        return "\(entityID) appears in \(place), so it gets no multi-view sheet (views \(views.joined(separator: ", "))). "
            + "Give a one-off element a single reference still (one sheet view or reference_images) or describe it in text; "
            + "a sheet is ordered only for an element that recurs across shots and must match."
    }
}

/// Production-pipeline ch. 3–4 (knowledge 3.6.0) at the Bible order: a multi-view sheet is ordered only for a
/// character, ensemble or prop that appears in at least two planned shots. A single view or reference still stays
/// open to every element, a sheet the Bible already holds unchanged is never re-judged, and projects on 3.1.1
/// keep ordering sheets for every element.
public enum ProductionSheetOrderGateV1 {
    /// Per shot, the texts that name what the shot shows: the subjects of its identity, prop and state
    /// obligations and its blocking lines.
    public static func subjects(in draft: ShotPlanningDraftV1) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for shot in draft.shots {
            let named = shot.obligations.filter { ProductionSheetOrderPolicyV1.subjectKinds.contains($0.kind) }.map(\.subject)
            out[shot.shotID, default: []] += named + shot.camera.blocking
        }
        return out
    }

    /// Per storyboard v1 step, the character and prop IDs it requests.
    public static func subjects(in storyboard: Storyboard) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for step in storyboard.allSteps() {
            out[step.id, default: []] += Array(step.characterViewRequest.keys) + step.propRequest
        }
        return out
    }

    /// The planned shots each Bible character, ensemble and prop appears in, keyed by entity ID. A shot shows an
    /// element when one of its subjects names the element's ID or name as a whole-word run ("the old lamp" names
    /// `old_lamp`). An identity variant and its base share their shots: they are one element in two states.
    public static func appearances(
        bible: Bible,
        subjectsByShot: [String: [String]],
        variants: [BibleIdentityVariantV1] = []
    ) -> [String: Set<String>] {
        let tokenized = subjectsByShot.mapValues { $0.map(Self.tokens) }
        var entities: [(id: String, name: String)] = []
        for item in bible.characters { entities.append((id: item.id, name: item.name)) }
        for item in bible.ensembles { entities.append((id: item.id, name: item.name)) }
        for item in bible.props { entities.append((id: item.id, name: item.name)) }
        var out: [String: Set<String>] = [:]
        for entity in entities {
            let patterns = [Self.tokens(entity.id), Self.tokens(entity.name)].filter { !$0.isEmpty }
            var shots = Set<String>()
            for (shotID, subjects) in tokenized
            where subjects.contains(where: { subject in patterns.contains { Self.contains(subject, run: $0) } }) {
                shots.insert(shotID)
            }
            out[entity.id] = shots
        }
        for variant in variants {
            guard out[variant.baseEntityID] != nil || out[variant.variantEntityID] != nil else { continue }
            let shared = (out[variant.baseEntityID] ?? []).union(out[variant.variantEntityID] ?? [])
            if out[variant.baseEntityID] != nil { out[variant.baseEntityID] = shared }
            if out[variant.variantEntityID] != nil { out[variant.variantEntityID] = shared }
        }
        return out
    }

    /// Elements whose written sheet holds two or more views and adds or changes at least one view against the
    /// Bible already saved, with the views the sheet holds after the write.
    public static func newMultiViewOrders(bible: Bible, previous: Bible?) -> [String: [String]] {
        var prior: [String: [String: String]] = [:]
        if let previous {
            for item in previous.characters { prior[item.id] = item.sheets }
            for item in previous.ensembles { prior[item.id] = item.sheets }
            for item in previous.props { prior[item.id] = item.sheets }
        }
        var current: [(id: String, sheets: [String: String])] = []
        for item in bible.characters { current.append((id: item.id, sheets: item.sheets)) }
        for item in bible.ensembles { current.append((id: item.id, sheets: item.sheets)) }
        for item in bible.props { current.append((id: item.id, sheets: item.sheets)) }
        var out: [String: [String]] = [:]
        for entry in current where entry.sheets.count >= 2 {
            let before = prior[entry.id] ?? [:]
            guard entry.sheets.contains(where: { before[$0.key] != $0.value }) else { continue }
            out[entry.id] = entry.sheets.keys.sorted()
        }
        return out
    }

    /// Every new multi-view sheet for an element that appears in fewer than
    /// `ProductionSheetOrderPolicyV1.minimumRecurringShots` planned shots. Empty for 3.1.1 projects.
    public static func violations(
        bible: Bible,
        previous: Bible?,
        appearances: [String: Set<String>],
        revision: ProductionKnowledgeRevisionV1
    ) -> [ProductionSheetOrderViolationV1] {
        guard ProductionReferencePlanningRevisionV1.applies(revision) else { return [] }
        let orders = newMultiViewOrders(bible: bible, previous: previous)
        guard !orders.isEmpty else { return [] }
        var known = appearances
        for id in orders.keys where known[id] == nil { known[id] = [] }
        let decisions = Dictionary(ProductionSheetOrderPolicyV1.decisions(appearances: known, revision: revision)
            .map { ($0.entityID, $0) }, uniquingKeysWith: { first, _ in first })
        return orders.keys.sorted().compactMap { id -> ProductionSheetOrderViolationV1? in
            guard decisions[id]?.ordersSheet != true else { return nil }
            return ProductionSheetOrderViolationV1(entityID: id, views: orders[id] ?? [], shotIDs: (known[id] ?? []).sorted())
        }
    }

    /// Blocks a Bible write that orders a multi-view sheet for a one-off element (3.6.0 only).
    public static func requireRecurringSheets(
        bible: Bible,
        previous: Bible?,
        appearances: [String: Set<String>],
        revision: ProductionKnowledgeRevisionV1
    ) throws {
        let found = violations(bible: bible, previous: previous, appearances: appearances, revision: revision)
        guard found.isEmpty else { throw GateBlocked(found.map(\.message).joined(separator: " ")) }
    }

    static func tokens(_ value: String) -> [String] {
        value.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func contains(_ tokens: [String], run: [String]) -> Bool {
        guard !run.isEmpty, run.count <= tokens.count else { return false }
        for start in 0...(tokens.count - run.count) where Array(tokens[start..<(start + run.count)]) == run {
            return true
        }
        return false
    }
}
