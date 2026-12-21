import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// The mandatory route declaration (platform-ui-workflows §0, SKILL rule 17) comes from the route
/// receipt; the 3.6.0 evidence only supplies the stored KEY a not-live-checked route cites and never
/// turns a route into a live-checked or executable one (R17, 3.4-§7).
@Suite("Route declaration from the generation route receipt")
@MainActor
struct GenerationRouteDeclarationTests {
    private func knowledge() throws -> ProductionKnowledgeArchiveV1 {
        try #require(try EngineProductionKnowledgeResourcesV1.loadArchive(revision: .v3_6_0))
    }

    private let higgsfieldMCP = ResolvedGenerationTarget(
        modelId: "seedance_2_5", provider: .higgsfield, endpoint: "generate_video",
        binding: ProviderBinding(provider: .higgsfield, transport: .mcp, kind: .generation,
                                 providerRef: "generate_video", billing: .subscription, modelParam: "seedance_2_5")
    )

    private func check(endpoint: String = "generate_video", observedAt: String = "2026-12-11T01:02:03Z") -> GenerationRouteReceipt.Check {
        GenerationRouteReceipt.Check(modelID: "seedance_2_5", provider: .higgsfield, transport: .mcp,
            endpoint: endpoint, modelParam: "seedance_2_5", scope: .toolSchema, source: "MCP tools/list",
            observedAt: observedAt, evidenceSHA256: String(repeating: "b", count: 64))
    }

    @Test("a live check of exactly this route is declared live-checked on its own day")
    func liveCheckedRoute() throws {
        let receipt = GenerationRouteReceipt(target: higgsfieldMCP, checks: [check()], capabilitySnapshot: nil)
        #expect(receipt.state == .liveChecked)
        let declaration = try GenerationRouteDeclaration(receipt: receipt, modelName: "Seedance 2.5",
                                                         operation: "generate_video", knowledge: knowledge())
        #expect(declaration.state == .liveChecked(date: "2026-12-11"))
        #expect(declaration.key == "HF-MCP@2026-12-11")
        #expect(declaration.receiptLine == "HF-MCP@2026-12-11 · Higgsfield → MCP → generate_video → Seedance 2.5 · generate_video"
            + " → tool_schema MCP tools/list @ 2026-12-11T01:02:03Z · live-checked 2026-12-11")
    }

    @Test("without a live check the route cites the newest stored receipt and stays not live-checked")
    func storedReferenceNeverBecomesALiveCheck() throws {
        // A check of another tool does not cover this route: the receipt stays from reference.
        let receipt = GenerationRouteReceipt(target: higgsfieldMCP, checks: [check(endpoint: "generate_image")],
                                             capabilitySnapshot: nil)
        #expect(receipt.state == .fromReference)
        let declaration = try GenerationRouteDeclaration(receipt: receipt, modelName: "Seedance 2.5",
                                                         operation: "generate_video", knowledge: knowledge())
        #expect(declaration.key == "HF-MCP@2026-12-10")
        #expect(declaration.checks.isEmpty)
        #expect(declaration.receiptLine == "HF-MCP@2026-12-10 · Higgsfield → MCP → generate_video → Seedance 2.5 · generate_video"
            + " · from reference HF-MCP@2026-12-10 (checked 2026-12-10), not live-checked this session;"
            + " confirm model and mode before running")

        // Without the pinned knowledge there is nothing to cite.
        let bare = try GenerationRouteDeclaration(receipt: receipt, modelName: "Seedance 2.5",
                                                  operation: "generate_video", knowledge: nil)
        #expect(bare.state == .unverified)
        #expect(bare.key == nil)
        #expect(bare.receiptLine == "Higgsfield → MCP → generate_video → Seedance 2.5 · generate_video"
            + " · not live-checked and no stored receipt for HF-MCP; confirm model and mode before running")
    }

    @Test("a route without a ledger receipt in the source is declared unverified, never from reference")
    func routeWithoutStoredReceipt() throws {
        let fal = ResolvedGenerationTarget(modelId: "fal-ai/kling-video/v3/pro/text-to-video", provider: .fal,
                                           endpoint: "fal-ai/kling-video/v3/pro/text-to-video", binding: nil)
        let receipt = GenerationRouteReceipt(target: fal, checks: [], capabilitySnapshot: nil)
        let declaration = try GenerationRouteDeclaration(receipt: receipt, modelName: "Kling 3.0",
                                                         operation: "generate_video", knowledge: knowledge())
        #expect(declaration.ledgerPrefix == "FAL-API")
        #expect(declaration.state == .unverified)
        #expect(declaration.receiptLine == "fal.ai → API → fal-ai/kling-video/v3/pro/text-to-video → Kling 3.0 · generate_video"
            + " · not live-checked and no stored receipt for FAL-API; confirm model and mode before running")
    }

    @Test("ledger prefixes follow the skill's ledger and its KEY grammar")
    func ledgerPrefixes() {
        #expect(GenerationRouteDeclaration.ledgerPrefix(provider: .higgsfield, transport: .api) == "HF-API")
        #expect(GenerationRouteDeclaration.ledgerPrefix(provider: .google, transport: .api) == "GEMINI-API")
        #expect(GenerationRouteDeclaration.ledgerPrefix(provider: .runway, transport: .mcp) == "RW-MCP")
        #expect(GenerationRouteDeclaration.ledgerPrefix(provider: .openart, transport: .mcp) == "OA-MCP")
        #expect(GenerationRouteDeclaration.day("2026-12-11T23:59:59Z") == "2026-12-11")
        #expect(GenerationRouteDeclaration.day("1970-01-01") == "1970-01-01")
        #expect(GenerationRouteDeclaration.day("yesterday") == nil)
        #expect(GenerationRouteDeclaration.day("2026-1-111") == nil)
    }

    @Test("the Render Slate's Run in row is the package's route declaration")
    func slateRunInIsTheDeclaration() async throws {
        // The fixture's fal API route without a live check: the skill stores no FAL-API receipt.
        let (payload, params) = try await GenerationRenderSlateTests.videoPayload(
            prompt: GenerationRenderSlateTests.prompt, routeChecks: [])
        #expect(payload.routeReceipt.state == .fromReference)
        let slate = try #require(try GenerationPackageV1.renderSlate(
            payload: payload, parameters: params, projectTitle: "Lightcat", modelName: "Seedance 2.5",
            facts: GenerationRenderSlateTests.facts, canonDraft: false, authorship: .agent, revision: .v3_6_0
        ))
        let declaration = try GenerationRouteDeclaration(receipt: payload.routeReceipt, modelName: "Seedance 2.5",
                                                         operation: payload.operation, knowledge: knowledge())
        #expect(slate.runIn == declaration.receiptLine)
        #expect(slate.runIn == "fal.ai → API → \(payload.target.endpoint) → Seedance 2.5 · generate_video"
            + " · not live-checked and no stored receipt for FAL-API; confirm model and mode before running")

        // A catalog check of exactly this route makes the row live-checked on the check's day.
        let target = payload.target
        let check = GenerationRouteReceipt.Check(
            modelID: target.modelId, provider: target.provider, transport: target.transport, endpoint: target.endpoint,
            modelParam: target.binding?.modelParam, scope: .modelCatalog, source: "fixture://catalog",
            observedAt: "2026-12-11T01:02:03Z", evidenceSHA256: String(repeating: "a", count: 64))
        let (checked, checkedParams) = try await GenerationRenderSlateTests.videoPayload(
            prompt: GenerationRenderSlateTests.prompt, routeChecks: [check])
        #expect(checked.routeReceipt.state == .liveChecked)
        let live = try #require(try GenerationPackageV1.renderSlate(
            payload: checked, parameters: checkedParams, projectTitle: "Lightcat", modelName: "Seedance 2.5",
            facts: GenerationRenderSlateTests.facts, canonDraft: false, authorship: .agent, revision: .v3_6_0
        ))
        #expect(live.runIn == "FAL-API@2026-12-11 · fal.ai → API → \(target.endpoint) → Seedance 2.5 · generate_video"
            + " → model_catalog fixture://catalog @ 2026-12-11T01:02:03Z · live-checked 2026-12-11")
    }
}
