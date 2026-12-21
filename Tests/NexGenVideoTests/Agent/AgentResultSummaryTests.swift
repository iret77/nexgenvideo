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

    @Test("recorded and new facts read their times as m:ss", arguments: [
        ("183.42 s", "3:03"),
        ("Beginn 110,96 s", "Beginn 1:51"),
        ("Irregular ~0–8.5 s, ~183 s", "Irregular ~0:00–0:09, ~3:03"),
        ("2.5 s per shot", "2.5 s per shot"),
        ("1980s look", "1980s look"),
        ("Refrain 2 – 110,96 s", "Refrain 2 – 1:51"),
        ("Refrain 2–110,96 s", "Refrain 2–110,96 s"),
        ("12.5 – 34.2 s", "0:13 – 0:34"),
        ("99999999999999999999 s", "99999999999999999999 s"),
        ("3:03", "3:03"),
    ])
    func timesReadAsClock(raw: String, shown: String) throws {
        let summary = try AgentResultSummary.parse(Self.args(["facts": [
            Self.fact(["kind": "duration", "label": "Duration", "value": raw, "note": raw]),
        ]]))
        #expect(summary.facts[0].value == shown)
        #expect(summary.facts[0].note == shown)
    }

    @Test("a name keeps the characters its owner chose")
    func namesStayVerbatim() throws {
        let summary = try AgentResultSummary.parse(Self.args(["facts": [
            Self.fact(["value": "take_12 60 s.mp3"]), Self.fact(["kind": "format", "label": "Format", "value": "1920 × 1080"]),
        ]]))
        #expect(summary.facts.map(\.value) == ["take_12 60 s.mp3", "1920 × 1080"])
        #expect(throws: Never.self) { try summary.requirePlainWording() }
    }

    @Test("the tool refuses facts that show internals and names the field", arguments: [
        ("tempo", "112 BPM (224 × 0.5)"),
        ("tempo", "112 BPM (= 224 x 0.5)"),
        ("structure", "8 sections, status resolved"),
        ("structure", "review_required"),
        ("audio", "Unavailable (macOS 26 path)"),
        ("note", "analysis/song.json"),
        ("note", "Boundaries from librosa"),
    ])
    func internalsAreRefused(kind: String, value: String) async {
        let harness = ToolHarness()
        let refused = await harness.runRaw("show_result_summary",
            args: Self.args(["facts": [Self.fact(["kind": kind, "label": "Finding", "value": value])]]))
        #expect(refused.isError)
        #expect(ToolHarness.textOf(refused).contains("show_result_summary.facts[0].value shows the internal detail"))
    }

    @Test("a note is refused even beside a name or a plain tempo", arguments: [
        ("tempo", "112 BPM", "× 0.5"), ("tempo", "112 BPM", "x2"), ("audio", "song.wav", "aus analysis/song.json"),
    ])
    func internalNotesAreRefused(kind: String, value: String, note: String) async {
        let harness = ToolHarness()
        let refused = await harness.runRaw("show_result_summary",
            args: Self.args(["facts": [Self.fact(["kind": kind, "label": "Finding", "value": value, "note": note])]]))
        #expect(refused.isError)
        #expect(ToolHarness.textOf(refused).contains("show_result_summary.facts[0].note shows the internal detail"))
    }

    @Test("plain analysis facts pass the tool", arguments: [
        ("structure", "4 × 8 Takte bei 112 BPM"), ("audio", "4x4 120 BPM.wav"), ("tempo", "112 BPM, max 2 changes"),
        ("tempo", "112 BPM"), ("structure", "8 sections, names are estimates"), ("note", "Irregular bars around 0:14–0:19"),
        ("file", "treatment/v1.md"),
    ])
    func plainFactsPass(kind: String, value: String) async {
        let harness = ToolHarness()
        let accepted = await harness.runRaw("show_result_summary",
            args: Self.args(["facts": [Self.fact(["kind": kind, "label": "Finding", "value": value])]]))
        #expect(!accepted.isError)
    }
}
