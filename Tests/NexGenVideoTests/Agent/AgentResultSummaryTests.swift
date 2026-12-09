import Foundation
import Testing
@testable import NexGenVideo

@MainActor
@Suite("show_result_summary tool")
struct AgentResultSummaryTests {
    private static func fact(_ overrides: [String: Any] = [:]) -> [String: Any] {
        let base: [String: Any] = ["kind": "track", "label": "Track", "value": "claude-mouse.mp3", "state": "ok"]
        return base.merging(overrides) { _, new in new }
    }

    private static func args(_ overrides: [String: Any] = [:]) -> [String: Any] {
        let base: [String: Any] = ["title": "Project set up", "outcome": "done", "facts": [fact()]]
        return base.merging(overrides) { _, new in new }
    }

    @Test("the schema is closed, requires every field, and advertises the parser's enums and bounds")
    func schemaMatchesParser() throws {
        let schema = try #require(ToolDefinitions.all.first { $0.name == .showResultSummary }).inputSchema
        #expect(schema["additionalProperties"] as? Bool == false)
        #expect(Set(schema["required"] as? [String] ?? []) == ["title", "outcome", "facts"])
        let properties = try #require(schema["properties"] as? [String: [String: Any]])
        #expect(properties["title"]?["maxLength"] as? Int == AgentResultSummary.maxTitleLength)
        #expect(properties["outcome"]?["enum"] as? [String] == ["done", "needs_review", "blocked"])
        let facts = try #require(properties["facts"])
        #expect(facts["minItems"] as? Int == 1)
        #expect(facts["maxItems"] as? Int == AgentResultSummary.maxFacts)
        let item = try #require(facts["items"] as? [String: Any])
        #expect(item["additionalProperties"] as? Bool == false)
        #expect(Set(item["required"] as? [String] ?? []) == ["kind", "label", "value", "state"])
        let fields = try #require(item["properties"] as? [String: [String: Any]])
        #expect(Set(fields.keys) == ["kind", "label", "value", "state", "note"])
        #expect(fields["state"]?["enum"] as? [String] == ["ok", "info", "attention", "missing", "failed"])
        #expect(fields["kind"]?["enum"] as? [String] == AgentResultSummary.FactKind.allCases.map(\.rawValue))
        #expect(fields["label"]?["maxLength"] as? Int == AgentResultSummary.maxLabelLength)
        #expect(fields["value"]?["maxLength"] as? Int == AgentResultSummary.maxValueLength)
        #expect(fields["note"]?["maxLength"] as? Int == AgentResultSummary.maxNoteLength)
    }

    @Test("the tool is a presentation tool: no writes, no phase guard, no lineage, always loaded")
    func toolIsPresentationOnly() {
        let tool = ToolName.showResultSummary
        #expect(!tool.isDurableWrite)
        #expect(!tool.isCanonicalArtifactWriter)
        #expect(!tool.usesCurrentPipelinePhase)
        #expect(tool.advancingPhase(args: Self.args()) == nil)
        #expect(!tool.writesPhaseArtifact(args: Self.args(), dataRoot: URL(fileURLWithPath: "/nonexistent")))
        #expect(ToolDefinitions.core.contains(tool))
        #expect(!PipelineAgentContract.currentPhaseTools.contains(tool))
        #expect(PipelineAgentContract.currentPhaseCapabilities.values.allSatisfy { !$0.contains(tool) })
    }

    @Test("the agent manual tells the agent to summarize every finished phase step")
    func instructionsNameTheTool() {
        #expect(AgentInstructions.presentationContract.contains("show_result_summary"))
        #expect(AgentInstructions.presentationContract.contains("before any approval request"))
    }

    @Test("a valid payload parses with trimmed text and typed enums")
    func validPayloadParses() throws {
        let summary = try AgentResultSummary.parse(Self.args([
            "title": "  Project set up ",
            "facts": [
                Self.fact(),
                Self.fact(["kind": "title", "label": "Title", "value": "Claude Mouse", "state": "info", "note": " from file name "]),
                Self.fact(["kind": "lyrics", "label": "Lyrics", "value": "Not found", "state": "missing"]),
            ],
        ]))
        #expect(summary.title == "Project set up")
        #expect(summary.outcome == .done)
        #expect(summary.facts.count == 3)
        #expect(summary.facts[0] == .init(kind: .track, label: "Track", value: "claude-mouse.mp3", state: .ok, note: nil))
        #expect(summary.facts[1].note == "from file name")
        #expect(summary.facts[2].state == .missing)
    }

    @Test("the parser rejects every payload outside the closed grammar")
    func invalidRootIsRejected() {
        let cases: [(String, [String: Any])] = [
            ("unknown root key", ["symbol": "star"]),
            ("unknown outcome", ["outcome": "finished"]),
            ("missing facts", ["facts": [Any]()]),
            ("too many facts", ["facts": Array(repeating: Self.fact(["kind": "note"]), count: AgentResultSummary.maxFacts + 1)]),
            ("blank title", ["title": "   "]),
            ("long title", ["title": String(repeating: "x", count: AgentResultSummary.maxTitleLength + 1)]),
        ]
        for (name, overrides) in cases {
            #expect(throws: ToolError.self, "\(name)") { try AgentResultSummary.parse(Self.args(overrides)) }
        }
    }

    @Test("the parser rejects every fact outside the closed grammar")
    func invalidFactIsRejected() {
        let cases: [(String, [String: Any])] = [
            ("unknown fact key", ["symbol": "star"]),
            ("unknown kind", ["kind": "lens"]),
            ("unknown state", ["state": "done"]),
            ("blank label", ["label": " "]),
            ("long value", ["value": String(repeating: "x", count: AgentResultSummary.maxValueLength + 1)]),
            ("empty note", ["note": ""]),
            ("non-string value", ["value": 120]),
        ]
        for (name, overrides) in cases {
            #expect(throws: ToolError.self, "\(name)") {
                try AgentResultSummary.parse(Self.args(["facts": [Self.fact(overrides)]]))
            }
        }
    }

    @Test("missing required fact fields are rejected")
    func missingFactFieldIsRejected() {
        for key in ["kind", "label", "value", "state"] {
            var fact = Self.fact()
            fact.removeValue(forKey: key)
            #expect(throws: ToolError.self, "\(key)") { try AgentResultSummary.parse(Self.args(["facts": [fact]])) }
        }
    }

    @Test("rendering reads only a valid transcript payload")
    func renderingParsesJSON() throws {
        let data = try JSONSerialization.data(withJSONObject: Self.args())
        #expect(AgentResultSummary.parse(inputJSON: String(decoding: data, as: UTF8.self))?.title == "Project set up")
        #expect(AgentResultSummary.parse(inputJSON: "{") == nil)
        #expect(AgentResultSummary.parse(inputJSON: #"{"title":"Done","outcome":"done","facts":[]}"#) == nil)
    }

    @Test("the executor accepts a valid summary and returns the exact violation otherwise")
    func executorValidatesAtTheToolBoundary() async {
        let harness = ToolHarness()
        let accepted = await harness.runRaw("show_result_summary", args: Self.args())
        #expect(!accepted.isError)
        #expect(ToolHarness.textOf(accepted).contains("Rendered the result card"))

        let badState = await harness.runRaw("show_result_summary", args: Self.args(["facts": [Self.fact(["state": "done"])]]))
        #expect(badState.isError)
        #expect(ToolHarness.textOf(badState).contains("show_result_summary.facts[0].state: expected one of"))

        let unknown = await harness.runRaw("show_result_summary", args: Self.args(["facts": [Self.fact(["icon": "star"])]]))
        #expect(unknown.isError)
        #expect(ToolHarness.textOf(unknown).contains("unknown field 'icon'"))

        let blank = await harness.runRaw("show_result_summary", args: Self.args(["facts": [Self.fact(["label": "  "])]]))
        #expect(blank.isError)
        #expect(ToolHarness.textOf(blank).contains("show_result_summary.facts[0].label must be a non-empty string"))

        let missing = await harness.runRaw("show_result_summary", args: ["title": "Done", "outcome": "done"])
        #expect(missing.isError)
        #expect(ToolHarness.textOf(missing).contains("missing required field 'facts'"))
    }
}
