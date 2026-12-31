import Foundation
import Testing
@testable import NexGenEngine

@Suite("Production style source selection")
struct ProductionStyleAdvisorTests {
    private var catalog: ProductionKnowledgeCatalogV1 {
        get throws { try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: .current) }
    }

    @Test("genre and constraints return at most two source candidates without approving spend")
    func genreAndConstraints() throws {
        let result = try ProductionStyleAdvisorV1.recommend(
            genre: "action",
            constraints: [.complexAction, .lowRerollBudget],
            catalog: catalog
        )
        #expect(result.candidates.map(\.directorID) == [
            "director-akira-kurosawa-motion-and-weather",
            "director-paul-greengrass-chaos-verit",
        ])
        #expect(result.candidates.count == 2)
        #expect(result.candidates.allSatisfy { !$0.feelsLike.isEmpty })
        #expect(result.candidates.flatMap(\.constraintTradeoffs).contains { $0.contains("action") || $0.contains("geography") })
    }

    @Test("genre selection precedes an explicitly named style")
    func genrePrecedesName() throws {
        let result = try ProductionStyleAdvisorV1.recommend(
            genre: "action",
            namedStyles: ["Fincher"],
            catalog: catalog
        )
        #expect(result.candidates.allSatisfy { $0.kind == .genre })
        #expect(result.candidates.map(\.directorID) == [
            "director-akira-kurosawa-motion-and-weather",
            "director-paul-greengrass-chaos-verit",
        ])
    }

    @Test("two directors become alternative dominant bases with scoped synthesis")
    func directorSynthesis() throws {
        let result = try ProductionStyleAdvisorV1.recommend(
            namedStyles: ["Greengrass", "Kurosawa"], catalog: catalog
        )
        #expect(result.candidates.count == 2)
        #expect(Set(result.candidates.map(\.directorID)) == [
            "director-paul-greengrass-chaos-verit",
            "director-akira-kurosawa-motion-and-weather",
        ])
        #expect(result.candidates.allSatisfy { $0.kind == .synthesis && $0.requiresDimensionChoice })
        #expect(result.candidates.allSatisfy { $0.synthesisSourceIDs.count == 1 })
        #expect(result.candidates.allSatisfy { $0.proposedSelection == nil })
    }

    @Test("Jarmusch alias resolves as one base, one signature and scoped Ozu deviations")
    func jarmuschAlias() throws {
        let result = try ProductionStyleAdvisorV1.recommend(namedStyles: ["Jarmusch"], catalog: catalog)
        let candidate = try #require(result.candidates.first)
        let selection = try #require(candidate.proposedSelection)
        #expect(candidate.kind == .alias)
        #expect(selection.directorID == "director-wim-wenders-the-seeing-road")
        #expect(selection.signatureID == "dop-robby-m-ller")
        #expect(Set(selection.overrides.map(\.dimension)) == [.camera, .timing, .lighting, .color])
        #expect(Set(selection.overrides.compactMap(\.sourceEntryID)) == [
            "director-yasujir-ozu-domestic-stillness",
            "dop-robby-m-ller",
        ])
        let resolved = try ResolvedProductionStyleV1.resolve(selection, catalog: catalog)
        #expect(resolved.value(.camera)?.contains("locked off") == true)
        #expect(resolved.criteria.contains { $0.source.recipeID == "director-yasujir-ozu-domestic-stillness" && $0.source.dimension == .timing })
    }

    @Test("house signatures and clashes never acquire a silent overlay")
    func pairingPolicy() throws {
        let fincher = try ProductionStyleAdvisorV1.recommend(namedStyles: ["Fincher"], catalog: catalog)
        #expect(fincher.candidates.first?.recommendedSignatureID == nil)
        #expect(fincher.candidates.first?.pairing.disposition == .embeddedHouseSignature)

        let rejected = ProductionStyleSelectionV1(
            directorID: "director-david-fincher-surgical-control",
            signatureID: "dop-emmanuel-lubezki",
            signatureDimensions: [.lighting, .color]
        )
        #expect(throws: ProductionKnowledgeErrorV1.self) {
            _ = try ResolvedProductionStyleV1.resolve(rejected, catalog: catalog)
        }
        let accepted = ProductionStyleSelectionV1(
            directorID: rejected.directorID,
            signatureID: rejected.signatureID,
            signatureDimensions: rejected.signatureDimensions,
            overrides: [
                .init(dimension: .lighting, value: "Natural light only.", reason: "User accepts the conflict with surgical control.",
                      sourceEntryID: "dop-emmanuel-lubezki", verification: .init(scope: .frame, evidenceKind: .image, criterion: "Light is visibly natural and motivated.")),
                .init(dimension: .color, value: "Naturalistic luminous grade.", reason: "User accepts the conflict with surgical control.",
                      sourceEntryID: "dop-emmanuel-lubezki", verification: .init(scope: .frame, evidenceKind: .image, criterion: "The grade remains naturalistic and luminous.")),
            ]
        )
        #expect(try ResolvedProductionStyleV1.resolve(accepted, catalog: catalog).selection == accepted)
    }

    @Test("Anderson with Storaro can replace color without replacing camera")
    func andersonStoraroColorOnly() throws {
        let recommendation = try ProductionStyleAdvisorV1.recommend(
            namedStyles: ["Wes Anderson", "Vittorio Storaro"],
            catalog: catalog
        )
        #expect(recommendation.candidates.first?.recommendedSignatureDimensions == [.color])
        let selection = ProductionStyleSelectionV1(
            directorID: "director-wes-anderson-symmetry-deadpan",
            signatureID: "dop-vittorio-storaro",
            signatureDimensions: [.color],
            overrides: [
                .init(
                    dimension: .color,
                    value: "Color changes carry the dramatic arc.",
                    reason: "Use Storaro only for the explicitly accepted color dimension.",
                    sourceEntryID: "dop-vittorio-storaro",
                    verification: .init(
                        scope: .sequence,
                        evidenceKind: .video,
                        criterion: "The planned color change is visible across the sequence."
                    )
                ),
            ]
        )
        let resolved = try ResolvedProductionStyleV1.resolve(selection, catalog: catalog)
        #expect(resolved.value(.color) == selection.overrides[0].value)
        #expect(resolved.value(.camera)?.contains("locked-off") == true)
        #expect(resolved.dimensions.first(where: { $0.dimension == .camera })?.sourceEntryID
            == selection.directorID)
    }

    @Test("known source gaps remain explicit gaps")
    func sourceGap() throws {
        let result = try ProductionStyleAdvisorV1.recommend(namedStyles: ["Michael Mann"], catalog: catalog)
        #expect(result.candidates.isEmpty)
        #expect(result.disclosure.first?.contains("No independent source recipe") == true)
    }

    @Test("Gilligan with a DoP package stays a house-signature decision, never a listed cross-pairing")
    func gilliganHouseSignature() {
        let pairing = ProductionStyleAdvisorV1.pairing(
            directorID: "director-vince-gilligan-procedural-corrosion", signatureID: "dop-greig-fraser")
        #expect(pairing.disposition == .embeddedHouseSignature)
        #expect(pairing.requiresExplicitTradeoffAcceptance)
        #expect(ProductionStyleAdvisorV2.standing(
            directorID: "director-vince-gilligan-procedural-corrosion", signatureID: "dop-greig-fraser") == .tension)
    }

    @Test("3.6.0 recipes are ASSUMED proposals: documented pairs are safe, clashes are named tensions")
    func creativeAuthorityProposals() throws {
        let current = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: .v3_6_0)
        let genre = try ProductionStyleAdvisorV2.recommend(revision: .v3_6_0, genre: "action", catalog: current)
        #expect(genre.schema == "production-style-recommendation/v2")
        #expect(genre.proposals.map(\.candidate.directorID) == [
            "director-akira-kurosawa-motion-and-weather",
            "director-paul-greengrass-chaos-verit",
        ])
        #expect(genre.proposals.allSatisfy { $0.status == .assumed && $0.offer.contains("ASSUMED") && $0.tension == nil })

        let documented = try ProductionStyleAdvisorV2.recommend(revision: .v3_6_0, namedStyles: ["Spielberg"], catalog: current)
        let safe = try #require(documented.proposals.first)
        #expect(safe.candidate.recommendedSignatureID == "dop-janusz-kami-ski")
        #expect(safe.standing == .safeProposal)
        #expect(safe.status == .assumed)
        #expect(safe.tension == nil)

        let clash = try ProductionStyleAdvisorV2.recommend(revision: .v3_6_0, namedStyles: ["Fincher", "Lubezki"], catalog: current)
        let tension = try #require(clash.proposals.first)
        #expect(tension.candidate.recommendedSignatureID == "dop-emmanuel-lubezki")
        #expect(tension.standing == .tension)
        #expect(tension.status == .assumed)
        #expect(tension.tension?.contains("the director decides") == true)
        #expect(tension.candidate.pairing.requiresExplicitTradeoffAcceptance)

        let withoutRecipes = try EngineProductionKnowledgeResourcesV1.loadBaseCatalog()
        #expect(throws: ProductionKnowledgeErrorV1.self) {
            _ = try ProductionStyleAdvisorV2.recommend(revision: .v3_6_0, genre: "action", catalog: withoutRecipes)
        }
    }

    @Test("recipes of another library version are refused, not used")
    func anotherLibraryVersionIsRefused() throws {
        let pinned = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: .v3_6_0)
        let other = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: .v3_8_2)
        func reason(_ body: () throws -> Void) -> String? {
            do { try body(); return nil } catch ProductionKnowledgeErrorV1.invalidValue(_, let reason) { return reason } catch { return "\(error)" }
        }
        #expect(reason { _ = try ProductionStyleAdvisorV2.recommend(revision: .v3_6_0, genre: "action", catalog: other) }
            == "The catalog holds blueprints 3.8.2, not the project's pinned 3.6.0.")
        let style = try ResolvedProductionStyleV1.resolve(.init(directorID: "director-edgar-wright-comedy-in-the-cut"), catalog: pinned)
        #expect(reason { _ = try style.assemblyOnlyAuditKeys(catalog: other) }
            == "The style was resolved against blueprints 3.6.0, not 3.8.2.")
    }

    @Test("assembly-only Verify checks come from the [edit] marker")
    func assemblyOnlyCriteria() throws {
        let selection = ProductionStyleSelectionV1(directorID: "director-edgar-wright-comedy-in-the-cut")
        let current = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: .v3_6_0)
        let style = try ResolvedProductionStyleV1.resolve(selection, catalog: current)
        let keys = try style.assemblyOnlyAuditKeys(catalog: current)
        #expect(keys == [
            "style.director-edgar-wright-comedy-in-the-cut.verify.0",
            "style.director-edgar-wright-comedy-in-the-cut.verify.1",
        ])
        #expect(keys.count < style.criteria.count)
    }

    @Test("no 3.6.0 assembly check can enter a still or frame gate")
    func assemblyChecksStayOffFrameGates() throws {
        let current = try EngineProductionKnowledgeResourcesV1.loadCatalog(revision: .v3_6_0)
        let library = try #require(current.library(id: "film-production-blueprints"))
        var assemblyChecks = 0
        for entry in library.entries where entry.id.rawValue.hasPrefix("director-") {
            let style = try ResolvedProductionStyleV1.resolve(.init(directorID: entry.id.rawValue), catalog: current)
            let keys = try style.assemblyOnlyAuditKeys(catalog: current)
            for criterion in style.criteria where keys.contains(criterion.auditKey) {
                #expect(criterion.scope != .frame)
                #expect(criterion.evidenceKind != .image)
                assemblyChecks += 1
            }
        }
        #expect(assemblyChecks == 34)
    }

    @Test("kept style deviations are logged append-only, once per criterion and reviewed cut")
    func deviationLog() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = try ProjectScaffold.initProject(home: home, name: "deviation-log")
        defer { try? FileManager.default.removeItem(at: home) }
        func deviation(_ fingerprint: String, reason: String) -> ProductionStyleDeviationV1 {
            .init(criterionID: "style.director-edgar-wright-comedy-in-the-cut.verify.0",
                  recipeID: "director-edgar-wright-comedy-in-the-cut", sourceClause: "cuts landing on the beat?",
                  expected: "cuts landing on the beat?", assemblyOnly: true, reviewFingerprint: fingerprint,
                  reason: reason, reviewer: "project-owner", recordedAt: "2026-12-11T00:00:00Z")
        }
        #expect(try ProductionStyleDeviationLogStoreV1.load(dataRoot: root) == nil)
        try ProductionStyleDeviationLogStoreV1.record([deviation("cut-a", reason: "The late cut is the joke.")], dataRoot: root)
        try ProductionStyleDeviationLogStoreV1.record([
            deviation("cut-a", reason: "A rewritten reason."),
            deviation("cut-b", reason: "Kept again on the recut."),
        ], dataRoot: root)
        let loaded = try ProductionStyleDeviationLogStoreV1.load(dataRoot: root)
        let log = try #require(loaded)
        #expect(log.entries.map(\.reviewFingerprint) == ["cut-a", "cut-b"])
        #expect(log.entries.first?.reason == "The late cut is the joke.")
        #expect(throws: (any Error).self) {
            try ProductionStyleDeviationLogStoreV1.record([deviation("cut-c", reason: "  ")], dataRoot: root)
        }
        #expect(try ProductionStyleDeviationLogStoreV1.load(dataRoot: root)?.entries.count == 2)
    }
}
