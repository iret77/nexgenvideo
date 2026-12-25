import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// R17 through the shared host tool: `get_production_knowledge` returns dated evidence with its
/// dates, ledger keys, confidence and receipt, refuses guidance as evidence, and changes no route.
/// The same tool serves both selectable agent backends, so the cold fixtures' retrieval runs through
/// it unchanged on either.
@Suite("Production knowledge evidence through the agent tool")
@MainActor
struct ProductionKnowledgeEvidenceToolTests {
    private func text(_ result: ToolResult) throws -> String {
        guard let first = result.content.first, case .text(let value) = first else {
            throw ToolError("Expected knowledge text.")
        }
        return value
    }

    private func dataRoot(pinned revision: ProductionKnowledgeRevisionV1?) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let revision { try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: url, revision: revision) }
        return url
    }

    private func json(_ value: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
    }

    @Test("evidence lists dated sections per domain with confidence and never as executable")
    func evidenceIndex() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let current = try dataRoot(pinned: .v3_6_0)
        let routesBefore = ModelCatalog.shared.routeChecks

        let legal = try json(text(executor.getProductionKnowledge(
            ["operation": "evidence", "domain": "legal"], dataRoot: current)))
        #expect(legal["executable"] as? Bool == false)
        #expect((legal["boundary"] as? String)?.contains("enables nothing") == true)
        let legalEntries = try #require(legal["evidence"] as? [[String: Any]])
        #expect(legalEntries.map { $0["entryID"] as? String } == ["post-audio-legal-60a38c77eb53"])
        let chapter = try #require(legalEntries.first)
        #expect((chapter["dates"] as? [String])?.contains("2026-12-09") == true)
        #expect((chapter["confidence"] as? [String])?.contains("verified") == true)
        #expect(chapter["executable"] as? Bool == false)

        // The Higgsfield MCP CIMD switch is dated platform evidence with its ledger key.
        let cimd = try json(text(executor.getProductionKnowledge(
            ["operation": "evidence", "domain": "platform", "query": "CIMD"], dataRoot: current)))
        let cimdEntries = try #require(cimd["evidence"] as? [[String: Any]])
        #expect(!cimdEntries.isEmpty)
        #expect(cimdEntries.contains { ($0["ledgerKeys"] as? [String])?.contains("HF-MCP@2026-12-09") == true })
        #expect(cimdEntries.allSatisfy { $0["domain"] as? String == "platform" && $0["executable"] as? Bool == false })

        let all = try json(text(executor.getProductionKnowledge(["operation": "evidence"], dataRoot: current)))
        #expect((all["total"] as? Int ?? 0) > 25)
        #expect(all["nextOffset"] as? Int == 25)

        // Reading evidence never records a route check or changes what the catalog may execute.
        #expect(ModelCatalog.shared.routeChecks == routesBefore)
    }

    @Test("one evidence record carries its receipt, dates and confidence; guidance is refused")
    func evidenceRecord() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let current = try dataRoot(pinned: .v3_6_0)
        let profiles = try text(executor.getProductionKnowledge(
            ["operation": "evidence", "entryID": "renderability §6"], dataRoot: current))
        #expect(profiles.contains("Evidence record: renderability-6790d7e0229e @ 3.6.0 (model, section)"))
        #expect(profiles.contains("\"executable\":false"))
        #expect(profiles.contains("\"receipt\":{\"archiveSHA256\":\"f962bc5b419c68a99046c04f328090d320bb82a4929914bedea0891d4abc29d4\""))
        #expect(profiles.contains("6. Model quick profiles"))

        #expect(throws: ToolError.self) {
            try executor.getProductionKnowledge(["operation": "evidence", "entryID": "W1"], dataRoot: current)
        }
        #expect(throws: ToolError.self) {
            try executor.getProductionKnowledge(
                ["operation": "evidence", "entryID": "renderability §6", "domain": "legal"], dataRoot: current)
        }
        #expect(throws: ToolError.self) {
            try executor.getProductionKnowledge(["operation": "evidence", "domain": "vendors"], dataRoot: current)
        }
        let legacy = try dataRoot(pinned: nil)
        #expect(throws: ToolError.self) {
            try executor.getProductionKnowledge(["operation": "evidence"], dataRoot: legacy)
        }
    }

    @Test("a plain read marks dated evidence as never executable and leaves guidance unmarked")
    func readMarksEvidence() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let current = try dataRoot(pinned: .v3_6_0)
        let legal = try text(executor.getProductionKnowledge(
            ["operation": "read", "entryID": "post-audio-legal ch. 20"], dataRoot: current))
        #expect(legal.contains("Evidence (never executable): {"))
        #expect(legal.contains("\"domain\":\"legal\""))
        let runbook = try text(executor.getProductionKnowledge(["operation": "read", "entryID": "W1"], dataRoot: current))
        #expect(!runbook.contains("Evidence (never executable)"))
    }

    /// The part of the cold fixture file this suite reads.
    private struct ColdSuite: Decodable {
        struct Case: Decodable {
            struct Frame: Decodable {
                let genre: String?
                let namedStyles: [String]
                let videoModel: String?
            }
            struct Expectation: Decodable { let requiredReads: [String] }
            let id: String
            let frame: Frame
            let expect: Expectation
        }
        let backends: [String]
        let forbiddenTools: [String]
        let cases: [Case]
    }

    private func coldSuite() throws -> ColdSuite {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("NexGenEngineTests/Fixtures/production-knowledge-cold-3.6/cold-tests.json")
        return try JSONDecoder().decode(ColdSuite.self, from: Data(contentsOf: url))
    }

    @Test("both selectable backends receive the knowledge tool the cold fixtures read through")
    func coldFixturesRunOnBothBackends() throws {
        let suite = try coldSuite()
        #expect(suite.backends == AgentBackend.selectableCases.map(\.rawValue))
        let tool = try #require(ToolDefinitions.all.first { $0.name == .getProductionKnowledge })
        let properties = try #require(tool.inputSchema["properties"] as? [String: [String: Any]])
        #expect((properties["operation"]?["enum"] as? [String])?.contains("evidence") == true)
        #expect(properties["domain"] != nil)
        let names = Set(ToolDefinitions.all.map(\.name.rawValue))
        for backend in AgentBackend.selectableCases {
            let capabilities = backend.runtimeDescriptor(toolNames: names).capabilities
            #expect(capabilities.supports(.executeHostTools), "\(backend.rawValue)")
            #expect(capabilities.toolNames.contains(ToolName.getProductionKnowledge.rawValue), "\(backend.rawValue)")
        }
        for forbidden in suite.forbiddenTools {
            #expect(ToolName(rawValue: forbidden) != nil, "\(forbidden) is no host tool")
        }
    }

    @Test("the real tool returns a genuine receipt for every read the intake fixture requires")
    func intakeFixtureThroughTheTool() throws {
        let suite = try coldSuite()
        let test = try #require(suite.cases.first { $0.id == "intake-retrieval" })
        let executor = ToolExecutor(editorProvider: { nil })
        let current = try dataRoot(pinned: .v3_6_0)
        let genre = try #require(test.frame.genre)
        let videoModel = try #require(test.frame.videoModel)
        let result = try text(executor.getProductionKnowledge([
            "operation": "read_plan", "plan": "new_project", "genre": genre,
            "named_styles": test.frame.namedStyles, "video_model": videoModel,
        ], dataRoot: current))
        let receipts = try result.matches(of: #/"receipt":(\{[^{}]*\})/#).map {
            try JSONDecoder().decode(ProductionKnowledgeArchiveV1.Receipt.self, from: Data($0.1.utf8))
        }
        #expect(receipts.count == test.expect.requiredReads.count)
        let archive = try #require(try EngineProductionKnowledgeResourcesV1.loadArchive(revision: .v3_6_0))
        for receipt in receipts {
            #expect(try archive.read(receipt.recordID).receipt == receipt, "\(receipt.recordID)")
        }
        let reads = receipts.compactMap { archive.record($0.recordID) }
        for reference in test.expect.requiredReads {
            let required = try #require(archive.record(reference) ?? archive.resolveCitation(reference), "\(reference)")
            #expect(reads.contains { $0.id == required.id || $0.sectionID == required.id }, "\(reference)")
        }
    }
}
