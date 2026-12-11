import Foundation

/// Reference planning rules of ai-film-production 3.6.0 (style-control §7 rule 6, production-pipeline
/// ch. 3–4). Projects pinned to 3.1.1 keep their behavior: every function here reports nothing for them.
public enum ProductionReferencePlanningRevisionV1 {
    /// True when the 3.6.0 reference planning rules bind the project.
    public static func applies(_ revision: ProductionKnowledgeRevisionV1) -> Bool {
        revision != .v3_1_1
    }
}

/// A planned reference that shows a subject but is not planned as that subject's identity reference.
public struct ProductionReferenceIdentityViolationV1: Codable, Sendable, Equatable {
    public let demandID: String
    public let assetID: String
    public let entityID: String
    public let semanticJobID: String

    public init(demandID: String, assetID: String, entityID: String, semanticJobID: String) {
        self.demandID = demandID
        self.assetID = assetID
        self.entityID = entityID
        self.semanticJobID = semanticJobID
    }

    public var message: String {
        "Reference \(demandID) (\(semanticJobID)) shows \(entityID), so it carries \(entityID)'s appearance into the take "
            + "whatever its job is, and where it differs from the sheet the image wins. Plan it as an identity reference "
            + "(identity_lock with is_required) after checking it against \(entityID)'s sheet on every persistent detail "
            + "(accessories, marks, state) and retouching the image where a detail is missing, or remove it."
    }
}

/// Style-control §7 rule 6: every reference that shows a subject is an identity reference, whatever job its
/// line gives it. Subjects are the bible's characters, ensembles and props; a plain location plate carries its
/// location by design and stays outside the rule.
public enum ProductionReferenceIdentityPolicyV1 {
    /// The canonical IDs of the bible's subjects: characters, ensembles and props.
    public static func subjectEntityIDs(bible: Bible) -> Set<String> {
        Set((bible.characters.map(\.id) + bible.ensembles.map(\.id) + bible.props.map(\.id))
            .map(ProductionIdentifierNormalizerV1.canonical).filter { !$0.isEmpty })
    }

    /// The subject an asset shows: its bound entity when that entity is a subject, for an image or video asset.
    /// Audio and geometry assets show no subject.
    public static func subjectEntityID(of asset: AssetGraphNodeV1, subjects: Set<String>) -> String? {
        guard asset.modality == .image || asset.modality == .video,
              let entity = asset.entityID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !entity.isEmpty,
              subjects.contains(ProductionIdentifierNormalizerV1.canonical(entity)) else { return nil }
        return entity
    }

    /// Every demand whose asset shows a subject and is not one of the requirement's identity references.
    /// Empty for 3.1.1 projects.
    public static func violations(
        demands: [ReferenceDemandV1],
        requirement: GenerationRequirementV1,
        graph: AssetGraphV1,
        subjects: Set<String>,
        revision: ProductionKnowledgeRevisionV1
    ) -> [ProductionReferenceIdentityViolationV1] {
        guard ProductionReferencePlanningRevisionV1.applies(revision) else { return [] }
        let assets = Dictionary(graph.assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let identity = Set(requirement.identityLockAssetIDs)
        return demands.sorted { $0.id < $1.id }.compactMap { demand -> ProductionReferenceIdentityViolationV1? in
            guard let asset = assets[demand.assetID],
                  let entity = subjectEntityID(of: asset, subjects: subjects),
                  !identity.contains(asset.id) else { return nil }
            return ProductionReferenceIdentityViolationV1(
                demandID: demand.id,
                assetID: asset.id,
                entityID: entity,
                semanticJobID: demand.semanticJobID
            )
        }
    }

    /// Blocks a shot plan whose subject-showing references are not identity references (3.6.0 only).
    public static func requireIdentityReferences(
        demands: [ReferenceDemandV1],
        requirement: GenerationRequirementV1,
        graph: AssetGraphV1,
        subjects: Set<String>,
        revision: ProductionKnowledgeRevisionV1
    ) throws {
        let found = violations(demands: demands, requirement: requirement, graph: graph, subjects: subjects,
                               revision: revision)
        guard found.isEmpty else {
            throw GateBlocked(found.map(\.message).joined(separator: " "))
        }
    }
}

/// Whether a bible element gets a multi-view sheet or a single reference.
public struct ProductionSheetDecisionV1: Codable, Sendable, Equatable {
    public let entityID: String
    public let shotIDs: [String]
    public let ordersSheet: Bool
    public let reason: String

    public init(entityID: String, shotIDs: [String], ordersSheet: Bool, reason: String) {
        self.entityID = entityID
        self.shotIDs = shotIDs
        self.ordersSheet = ordersSheet
        self.reason = reason
    }
}

/// Production-pipeline ch. 3–4 (3.6.0): a sheet is ordered only for an element that recurs across shots and
/// must match; a one-off element comes from a single reference still or from text. The asset budget goes to
/// continuity, not to everything in frame.
public enum ProductionSheetOrderPolicyV1 {
    /// An element needs a sheet when it appears in at least this many shots.
    public static let minimumRecurringShots = 2

    static let subjectKinds: Set<ShotPlanningDraftV1.Obligation.Kind> = [.characterIdentity, .prop, .stateVariant]

    /// Character and prop appearances per shot of a shot-planning draft, keyed by the canonical obligation
    /// subject.
    public static func appearances(in draft: ShotPlanningDraftV1) -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for shot in draft.shots {
            for obligation in shot.obligations where subjectKinds.contains(obligation.kind) {
                let key = canonical(obligation.subject)
                guard !key.isEmpty else { continue }
                out[key, default: []].insert(shot.shotID)
            }
        }
        return out
    }

    /// Entity appearances per shot of an execution plan, from each shot's blocking.
    public static func appearances(in plan: ExecutionPlanV1) -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for shot in plan.shots {
            for blocking in shot.blocking {
                let key = canonical(blocking.entityID)
                guard !key.isEmpty else { continue }
                out[key, default: []].insert(shot.id)
            }
        }
        return out
    }

    /// Character and prop requests per step of a storyboard v1 (Music Video's step-level asset demand).
    public static func appearances(in storyboard: Storyboard) -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for step in storyboard.allSteps() {
            for id in Array(step.characterViewRequest.keys) + step.propRequest {
                let key = canonical(id)
                guard !key.isEmpty else { continue }
                out[key, default: []].insert(step.id)
            }
        }
        return out
    }

    /// One decision per element. 3.6.0: a sheet only for an element in two or more shots. 3.1.1 has no
    /// recurrence rule, so every element keeps its sheet.
    public static func decisions(
        appearances: [String: Set<String>],
        revision: ProductionKnowledgeRevisionV1
    ) -> [ProductionSheetDecisionV1] {
        appearances.keys.sorted().map { entity -> ProductionSheetDecisionV1 in
            let shots = (appearances[entity] ?? []).sorted()
            guard ProductionReferencePlanningRevisionV1.applies(revision) else {
                return .init(entityID: entity, shotIDs: shots, ordersSheet: true,
                             reason: "Knowledge 3.1.1 has no recurrence rule for sheets.")
            }
            if shots.count >= minimumRecurringShots {
                return .init(entityID: entity, shotIDs: shots, ordersSheet: true,
                             reason: "Recurs in \(shots.count) shots and must match across them: order a sheet.")
            }
            return .init(entityID: entity, shotIDs: shots, ordersSheet: false,
                         reason: "Appears in one shot only: use a single reference still or text, no sheet.")
        }
    }

    /// Bible characters and props that carry a multi-view sheet but appear in fewer than two shots.
    /// Empty for 3.1.1 projects. Elements absent from `appearances` count as appearing in no shot.
    public static func unrecurringSheets(
        bible: Bible,
        appearances: [String: Set<String>],
        revision: ProductionKnowledgeRevisionV1
    ) -> [String] {
        guard ProductionReferencePlanningRevisionV1.applies(revision) else { return [] }
        func shotCount(id: String, name: String) -> Int {
            Set([canonical(id), canonical(name)].filter { !$0.isEmpty })
                .reduce(into: Set<String>()) { result, key in result.formUnion(appearances[key] ?? []) }
                .count
        }
        var out: [String] = []
        for character in bible.characters where !character.sheets.isEmpty
            && shotCount(id: character.id, name: character.name) < minimumRecurringShots {
            out.append(character.id)
        }
        for prop in bible.props where !prop.sheets.isEmpty
            && shotCount(id: prop.id, name: prop.name) < minimumRecurringShots {
            out.append(prop.id)
        }
        return out.sorted()
    }

    static func canonical(_ value: String) -> String {
        ProductionIdentifierNormalizerV1.canonical(value)
    }
}
