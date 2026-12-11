import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Production knowledge retrieval")
@MainActor
struct ProductionKnowledgeToolTests {
    private func text(_ result: ToolResult) throws -> String {
        guard let first = result.content.first, case .text(let value) = first else {
            throw ToolError("Expected knowledge text.")
        }
        return value
    }

    @Test("named recipes are searchable and the complete blueprint index is pageable")
    func recipeSearch() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let named = try text(executor.getProductionKnowledge(["operation": "search", "query": "Wes Anderson"]))
        #expect(named.contains("director-wes-anderson-symmetry-deadpan"))
        let first = try text(executor.getProductionKnowledge(["operation": "search", "query": "film-production-blueprints"]))
        let object = try #require(JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any])
        #expect(object["total"] as? Int == 42)
        #expect(object["nextOffset"] as? Int == 25)
        let last = try text(executor.getProductionKnowledge(["operation": "search", "query": "film-production-blueprints", "offset": 25]))
        let remaining = try #require(JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any])
        #expect((remaining["entries"] as? [[String: String]])?.count == 17)
        #expect(remaining["nextOffset"] == nil)
    }

    @Test("a complete runbook retains its final constraints and NGV precedence")
    func completeProcedure() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let result = try text(executor.getProductionKnowledge([
            "operation": "read", "entryID": "film-production-workflows/workflows-a32d2b8635bd",
        ]))
        #expect(result.contains("W10 — Storyboard-first production model"))
        #expect(result.contains("a document beside the bible is ignored by the next session"))
        #expect(result.contains("ngv-phase-order"))
        #expect(result.contains("0333751214c7af17977dd33f0ba88ba9c352421e"))
        #expect(result.contains("not_observed"))
    }

    @Test("style recommendation exposes aliases and source tradeoffs as structured JSON")
    func styleRecommendation() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let result = try text(executor.getProductionKnowledge([
            "operation": "recommend_style",
            "named_styles": ["Jarmusch"],
            "constraints": ["low_reroll_budget"],
        ]))
        let decoded = try JSONDecoder().decode(ProductionStyleRecommendationV1.self, from: Data(result.utf8))
        let candidate = try #require(decoded.candidates.first)
        #expect(decoded.candidates.count == 1)
        #expect(candidate.kind == .alias)
        #expect(candidate.proposedSelection?.directorID == "director-wim-wenders-the-seeing-road")
        #expect(candidate.proposedSelection?.signatureID == "dop-robby-m-ller")
        #expect(candidate.synthesisSourceIDs == ["director-yasujir-ozu-domestic-stillness"])
    }

    @Test("retrieved procedures preserve operational counterexamples")
    func operationalCounterexamples() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let always = try text(executor.getProductionKnowledge([
            "operation": "read",
            "entryID": "film-production-skill/skill-f468f0c333ce",
        ]))
        #expect(always.contains("reflections as texture are green"))
        #expect(always.contains("a hand close-up is allowed only as a short single-action beat"))
        #expect(always.contains("cut away before the fine work"))

        let extensionDoctrine = try text(executor.getProductionKnowledge([
            "operation": "read",
            "entryID": "film-production-video-prompting/video-prompting-2d077c405e26",
        ]))
        #expect(extensionDoctrine.contains("never extend the draft"))
        #expect(extensionDoctrine.contains("video_extension"))

        let environment = try text(executor.getProductionKnowledge([
            "operation": "read",
            "entryID": "film-production-pixar-look/pixar-look-fdcec6b2c0f0",
        ]))
        #expect(environment.contains("Brightness is the deciding factor"))
        #expect(environment.contains("dark target scenes"))

        let ozu = try text(executor.getProductionKnowledge([
            "operation": "read",
            "entryID": "film-production-blueprints/director-yasujir-ozu-domestic-stillness",
        ]))
        #expect(ozu.contains("the 360° assembly happens in the NLE, not inside a take"))
        #expect(ozu.contains("state the axis in every one of those prompts"))
    }

    private func dataRoot(pinned revision: ProductionKnowledgeRevisionV1?) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let revision { try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: url, revision: revision) }
        return url
    }

    @Test("every operation reads the catalog of the project's pinned revision")
    func pinnedRevisionCatalog() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let current = try dataRoot(pinned: .v3_6_0)
        let legacy = try dataRoot(pinned: nil)
        let evidence = "film-production-agent-models/agent-models-133089c76cc8"
        let legacyW10 = "film-production-workflows/workflows-a32d2b8635bd"

        let read = try text(executor.getProductionKnowledge(["operation": "read", "entryID": evidence], dataRoot: current))
        #expect(read.contains("Knowledge entry: \(evidence) @ 3.6.0"))
        #expect(read.contains("46a02f2038df1944ff58ff435fb406010f76b3e8"))
        #expect(throws: (any Error).self) {
            try executor.getProductionKnowledge(["operation": "read", "entryID": legacyW10], dataRoot: current)
        }
        #expect(throws: (any Error).self) {
            try executor.getProductionKnowledge(["operation": "read", "entryID": evidence], dataRoot: legacy)
        }
        let legacyRead = try text(executor.getProductionKnowledge(["operation": "read", "entryID": legacyW10], dataRoot: legacy))
        #expect(legacyRead.contains("@ 3.1.1"))

        let search = try text(executor.getProductionKnowledge(["operation": "search", "query": "W1 new project"], dataRoot: current))
        let object = try #require(JSONSerialization.jsonObject(with: Data(search.utf8)) as? [String: Any])
        let entries = try #require(object["entries"] as? [[String: String]])
        #expect(object["sourceVersion"] as? String == "3.6.0")
        #expect(!entries.isEmpty && entries.allSatisfy { $0["version"] != "3.1.1" })
        #expect(entries.contains { $0["entryID"] == "W1" && $0["kind"] == "runbook" })
        let legacySearch = try text(executor.getProductionKnowledge(["operation": "search", "query": "W1 new project"], dataRoot: legacy))
        #expect(!legacySearch.contains("\"kind\""))
        #expect(!legacySearch.contains("3.6.0"))
    }

    @Test("an explicit source version never mixes revisions inside a project")
    func sourceVersionFollowsThePin() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let current = try dataRoot(pinned: .v3_6_0)
        let legacy = try dataRoot(pinned: nil)
        let query: [String: Any] = ["operation": "search", "query": "W1"]
        #expect(throws: ToolError.self) {
            try executor.getProductionKnowledge(query.merging(["sourceVersion": "3.1.1"]) { $1 }, dataRoot: current)
        }
        #expect(throws: ToolError.self) {
            try executor.getProductionKnowledge(query.merging(["sourceVersion": "3.6.0"]) { $1 }, dataRoot: legacy)
        }
        #expect(throws: ToolError.self) {
            try executor.getProductionKnowledge(query.merging(["sourceVersion": "3.4"]) { $1 }, dataRoot: nil)
        }
        let matching = try text(executor.getProductionKnowledge(query.merging(["sourceVersion": "3.6.0"]) { $1 }, dataRoot: current))
        #expect(matching.contains("\"sourceVersion\":\"3.6.0\""))
        let withoutProject = try text(executor.getProductionKnowledge(query.merging(["sourceVersion": "3.6.0"]) { $1 }, dataRoot: nil))
        #expect(withoutProject.contains("\"sourceVersion\":\"3.6.0\""))
        let defaultWithoutProject = try text(executor.getProductionKnowledge(query, dataRoot: nil))
        #expect(defaultWithoutProject.contains("\"sourceVersion\":\"3.1.1\""))

        let damaged = try dataRoot(pinned: nil)
        try Data(#"{"revision":"9.9.9","schema":"production-knowledge-pin/v1","sourceCommit":"0"}"#.utf8)
            .write(to: ProductionKnowledgePinStoreV1.url(dataRoot: damaged))
        #expect(throws: ToolError.self) { try executor.getProductionKnowledge(query, dataRoot: damaged) }
    }

    @Test("3.6.0 read plans return the loading map and one technique with receipts")
    func readPlans() throws {
        let executor = ToolExecutor(editorProvider: { nil })
        let current = try dataRoot(pinned: .v3_6_0)
        let plan = try text(executor.getProductionKnowledge([
            "operation": "read_plan", "plan": "new_project", "genre": "Horror",
            "named_styles": ["Kubrick"], "video_model": "Seedance 2.5",
        ], dataRoot: current))
        for id in ["W1", "story-structures-c495ceb9495d", "genre-baselines-fc0a41b8eecb", "W7"] {
            #expect(plan.contains("\"recordID\":\"\(id)\""))
        }
        #expect(!plan.contains("\"recordID\":\"renderability-6790d7e0229e\""))
        #expect(!plan.contains("\"recordID\":\"genre-baselines-89739f0f5f06\""))
        #expect(plan.contains("utf8Bytes"))
        #expect(plan.contains("Nothing more before the director's first answer"))

        let technique = try text(executor.getProductionKnowledge([
            "operation": "read_plan", "plan": "technique", "technique": "B",
        ], dataRoot: current))
        #expect(technique.contains("\"recordID\":\"video-prompting-2754d80e7b56-u14442\""))
        #expect(!technique.contains("\"recordID\":\"video-prompting-2754d80e7b56\""))
        #expect(!technique.contains("Form — eight elements"))
        #expect(technique.contains("never selects or approves the project's technique"))
        #expect(throws: ToolError.self) {
            try executor.getProductionKnowledge(["operation": "read_plan", "technique": "C"], dataRoot: current)
        }
        #expect(throws: ToolError.self) {
            try executor.getProductionKnowledge(["operation": "read_plan", "plan": "new_project", "technique": "A"],
                                                dataRoot: current)
        }

        let runbook = try text(executor.getProductionKnowledge(["operation": "read", "entryID": "W1"], dataRoot: current))
        #expect(runbook.contains("W1 — New project"))
        #expect(runbook.contains("f962bc5b419c68a99046c04f328090d320bb82a4929914bedea0891d4abc29d4"))
        let cited = try text(executor.getProductionKnowledge(["operation": "read", "entryID": "renderability §6"], dataRoot: current))
        #expect(cited.contains("Knowledge record: renderability-6790d7e0229e for citation \"renderability §6\" @ 3.6.0"))
        #expect(cited.contains("6. Model quick profiles"))

        let legacy = try dataRoot(pinned: nil)
        #expect(throws: ToolError.self) {
            try executor.getProductionKnowledge(["operation": "read_plan", "plan": "new_project"], dataRoot: legacy)
        }
        #expect(throws: (any Error).self) {
            try executor.getProductionKnowledge(["operation": "read", "entryID": "W1"], dataRoot: legacy)
        }
        #expect(throws: (any Error).self) {
            try executor.getProductionKnowledge(["operation": "read", "entryID": "renderability §6"], dataRoot: legacy)
        }
    }
}
