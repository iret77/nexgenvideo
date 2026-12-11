import Foundation

/// How a proposed package stands against the 3.6.0 harmony map (director-recipes, "Harmony map").
public enum ProductionStyleStandingV2: String, Codable, Sendable {
    /// No DoP package is proposed with this recipe.
    case noSignature = "no_signature"
    /// The recipe carries its own house image grammar.
    case houseSignature = "house_signature"
    /// Documented partnership, offered as a safe proposal.
    case safeProposal = "safe_proposal"
    /// Recommended cross-pairing, offered as an informed experiment.
    case informedExperiment = "informed_experiment"
    /// Tension: the cost is named and the director decides.
    case tension
    /// The harmony map does not list this pairing.
    case unlisted
}

/// Decision status of a proposal. Every style or genre default stays ASSUMED until the director confirms it.
public enum ProductionStyleDecisionStatusV2: String, Codable, Sendable {
    case assumed = "ASSUMED"
}

/// One recipe proposal for a project pinned to knowledge 3.6.0 or later.
public struct ProductionStyleProposalV2: Codable, Sendable, Equatable {
    public let candidate: ProductionStyleCandidateV1
    public let status: ProductionStyleDecisionStatusV2
    public let standing: ProductionStyleStandingV2
    /// How the proposal is offered to the director.
    public let offer: String
    /// The named cost of a tension; nil for every other standing.
    public let tension: String?
    /// What the director decides before the proposal stops being ASSUMED.
    public let decision: String
}

/// Style recommendation for projects pinned to 3.6.0: the V1 candidates offered as proposals.
public struct ProductionStyleRecommendationV2: Codable, Sendable, Equatable {
    public static let schemaVersion = "production-style-recommendation/v2"

    public let schema: String
    public let knowledgeRevision: ProductionKnowledgeRevisionV1
    public let libraryVersion: String
    public let proposals: [ProductionStyleProposalV2]
    public let clarification: [String]
    public let disclosure: [String]
    public let authority: String
}

/// Creative-authority recommendation for 3.6.0-pinned projects (skill 3.6.0 director-recipes and
/// genre-baselines): recipes, pairings and genre defaults are proposals marked ASSUMED, documented
/// pairs are safe proposals, cross-pairings informed experiments, and clashes are tensions whose
/// cost is named while the director decides.
///
/// Projects without a pin (3.1.1) keep `ProductionStyleAdvisorV1.recommend` and its unchanged
/// output; this advisor refuses the legacy revision.
public enum ProductionStyleAdvisorV2 {
    public static let authority = "Creative choices belong to the director. Recipes, DoP pairings and genre defaults are proposals marked ASSUMED until the director confirms, adapts or replaces them; technical limits (route capacity, canon) still block."

    public static func recommend(
        revision: ProductionKnowledgeRevisionV1,
        genre: String? = nil,
        namedStyles: [String] = [],
        moods: [String] = [],
        constraints: [ProductionStyleConstraintV1] = [],
        catalog: ProductionKnowledgeCatalogV1
    ) throws -> ProductionStyleRecommendationV2 {
        guard revision != .legacy else {
            throw invalid("Projects without a knowledge pin keep the 3.1.1 style recommendation unchanged.")
        }
        guard let library = catalog.library(id: "film-production-blueprints") else {
            throw ProductionKnowledgeErrorV1.missingResource("film-production-blueprints")
        }
        guard library.version.rawValue == revision.rawValue else {
            throw invalid("The catalog holds blueprints \(library.version.rawValue), not the project's pinned \(revision.rawValue).")
        }
        let base = try ProductionStyleAdvisorV1.recommend(genre: genre, namedStyles: namedStyles, moods: moods,
                                                          constraints: constraints, catalog: catalog)
        let proposals = base.candidates.map { proposal($0, genre: genre) }
        var clarification = base.clarification
        if !proposals.isEmpty {
            clarification.append("Confirm, adapt or replace the proposal; unanswered, it ships marked ASSUMED and stays the director's to veto.")
        }
        return .init(schema: ProductionStyleRecommendationV2.schemaVersion, knowledgeRevision: revision,
                     libraryVersion: base.libraryVersion, proposals: proposals, clarification: clarification,
                     disclosure: base.disclosure, authority: authority)
    }

    /// The harmony-map standing of a director recipe with an optional DoP signature.
    public static func standing(directorID: String, signatureID: String?) -> ProductionStyleStandingV2 {
        standing(ProductionStyleAdvisorV1.pairing(directorID: directorID, signatureID: signatureID))
    }

    static func standing(_ pairing: ProductionStylePairingAssessmentV1) -> ProductionStyleStandingV2 {
        switch pairing.disposition {
        case .none: return .noSignature
        case .embeddedHouseSignature: return pairing.requiresExplicitTradeoffAcceptance ? .tension : .houseSignature
        case .documented: return .safeProposal
        case .crossPairing: return .informedExperiment
        case .clash: return .tension
        case .unlisted: return .unlisted
        }
    }

    private static func proposal(_ candidate: ProductionStyleCandidateV1, genre: String?) -> ProductionStyleProposalV2 {
        let standing = Self.standing(candidate.pairing)
        let tension: String? = standing == .tension
            ? "Tension: " + candidate.pairing.explanation + " Name the cost; the director decides, and a deliberate combination goes into the bible."
            : nil
        let decision: String
        switch standing {
        case .tension:
            decision = "The director decides whether to combine; a deliberate combination needs a reasoned override for every selected DoP dimension."
        case .unlisted:
            decision = "The director decides whether to combine; keep the director dominant and give a reason for every selected DoP dimension."
        case .noSignature, .houseSignature, .safeProposal, .informedExperiment:
            decision = "The director confirms, adapts or replaces it; until then it ships marked ASSUMED."
        }
        return .init(candidate: candidate, status: .assumed, standing: standing,
                     offer: offer(candidate, standing: standing, genre: genre), tension: tension, decision: decision)
    }

    private static func offer(_ candidate: ProductionStyleCandidateV1, standing: ProductionStyleStandingV2,
                              genre: String?) -> String {
        let source: String
        switch candidate.kind {
        case .genre:
            source = "Genre default" + (genre.map { " for \($0)" } ?? "") + " from the genre-baselines shortlist, shown as an ASSUMED working value for the director's veto; an override replaces it."
        case .mood:
            source = "Mood-table proposal; the director picks."
        case .explicit:
            source = "Proposal for the package the director named."
        case .alias:
            source = "Disclosed alias compiled from existing packages, offered as a proposal."
        case .nearestMatch:
            source = "Closest package here, disclosed as the nearest match, never a silent substitute."
        case .synthesis:
            source = "Synthesis proposal: one dominant base; the director decides each deviation dimension by dimension."
        }
        let pairing: String
        switch standing {
        case .noSignature: pairing = ""
        case .houseSignature: pairing = " The recipe carries its own image grammar; no DoP package is added."
        case .safeProposal: pairing = " Documented partnership, offered as a safe proposal."
        case .informedExperiment: pairing = " Recommended cross-pairing, offered as an informed experiment."
        case .tension: pairing = " The pairing is a tension; its cost is named below."
        case .unlisted: pairing = " The harmony map does not list this pairing."
        }
        return source + pairing + " The director decides."
    }

    private static func invalid(_ reason: String) -> ProductionKnowledgeErrorV1 {
        .invalidValue(path: "production-style-advisor-v2", reason: reason)
    }
}

extension ResolvedProductionStyleV1 {
    /// Audit keys of the criteria that are assembly checks (`[edit]` in the source Verify line): they
    /// run at the NLE stage and never gate a still, a take or a reroll. Read from the catalog the
    /// style was resolved against; libraries without the marker (3.1.1) yield an empty set.
    public func assemblyOnlyAuditKeys(catalog: ProductionKnowledgeCatalogV1) throws -> Set<String> {
        guard let library = catalog.library(id: "film-production-blueprints") else {
            throw ProductionKnowledgeErrorV1.missingResource("film-production-blueprints")
        }
        guard library.version.rawValue == libraryVersion else {
            throw ProductionKnowledgeErrorV1.invalidValue(path: "resolved-production-style",
                reason: "The style was resolved against blueprints \(libraryVersion), not \(library.version.rawValue).")
        }
        struct Marker: Decodable {
            let id: String
            let assemblyOnly: Bool?
        }
        let prefix = "Blueprint verification: "
        let recipes = Set(criteria.map(\.source.recipeID))
        var marked = Set<String>()
        for entry in library.entries where recipes.contains(entry.id.rawValue) {
            for guidance in entry.guidance where guidance.hasPrefix(prefix) {
                let marker = try JSONDecoder().decode(Marker.self, from: Data(guidance.dropFirst(prefix.count).utf8))
                if marker.assemblyOnly == true { marked.insert(marker.id) }
            }
        }
        return Set(criteria.filter { marked.contains($0.source.id) }.map(\.auditKey))
    }
}
