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
        let shapes = try #require(item["anyOf"] as? [[String: Any]])
        var kinds: [String] = []
        for shape in shapes {
            #expect(shape["additionalProperties"] as? Bool == false)
            let fields = try #require(shape["properties"] as? [String: [String: Any]])
            let own = try #require(fields["kind"]?["enum"] as? [String])
            kinds += own
            let content: Set<String> = switch own {
            case ["duration"]: ["seconds"]
            case ["time_range"]: ["startSeconds", "endSeconds"]
            case ["tempo"]: ["bpm"]
            default: ["value"]
            }
            #expect(Set(fields.keys) == content.union(["kind", "label", "state", "note"]))
            #expect(Set(shape["required"] as? [String] ?? []) == content.union(["kind", "label", "state"]))
            #expect(fields["state"]?["enum"] as? [String] == ["ok", "info", "attention", "missing", "failed"])
            #expect(fields["label"]?["maxLength"] as? Int == AgentResultSummary.maxLabelLength)
            #expect(fields["note"]?["maxLength"] as? Int == AgentResultSummary.maxNoteLength)
            if content == ["value"] {
                #expect(fields["value"]?["maxLength"] as? Int == AgentResultSummary.maxValueLength)
            } else {
                #expect(content.allSatisfy { fields[$0]?["type"] as? String == "number" })
            }
        }
        #expect(kinds.count == AgentResultSummary.FactKind.allCases.count)
        #expect(Set(kinds) == Set(AgentResultSummary.FactKind.allCases.map(\.rawValue)))
    }

    @Test("a problem states its consequence; a stored pending state without one stays neutral")
    func attentionNeedsAConsequence() throws {
        let pending = Self.fact(["kind": "note", "label": "Models", "value": "Not yet chosen", "state": "attention"])
        #expect(throws: ToolError.self) { try AgentResultSummary.parse(Self.args(["facts": [pending]])) }
        let finding = pending.merging(["note": "Cuts follow sections"]) { _, new in new }
        #expect(try AgentResultSummary.parse(Self.args(["facts": [finding]])).facts.first?.state == .attention)
        func stored(_ fact: [String: Any]) throws -> AgentResultSummary.FactState? {
            let data = try JSONSerialization.data(withJSONObject: Self.args(["facts": [fact]]))
            return AgentResultSummary.parse(inputJSON: String(decoding: data, as: UTF8.self))?.facts.first?.state
        }
        #expect(try stored(pending) == .info)
        #expect(try stored(finding) == .attention)
    }

    private static func measured(_ kind: String, _ numbers: [String: Any]) -> [String: Any] {
        ["kind": kind, "label": "Song", "state": "ok"].merging(numbers) { _, new in new }
    }

    @Test("the host writes out measured numbers")
    func measuredFactsAreFormatted() throws {
        let cases: [(String, [String: Any], String)] = [
            ("duration", ["seconds": 183.42], "3:03"),
            ("duration", ["seconds": 59.6], "1:00"),
            ("time_range", ["startSeconds": 14.2, "endSeconds": 85], "0:14–1:25"),
            ("tempo", ["bpm": 111.8], "112 BPM"),
        ]
        for (kind, numbers, expected) in cases {
            let args = Self.args(["facts": [Self.measured(kind, numbers)]])
            let fact = try #require(try AgentResultSummary.parse(args).facts.first)
            #expect(fact.value == expected)
            #expect(fact.displayValue == expected)
            let stored = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
            #expect(AgentResultSummary.parse(inputJSON: stored)?.facts.first?.value == expected)
        }
    }

    @Test("a measured fact without its numbers is refused with a rule the agent can follow", arguments: [
        ("duration", "seconds"), ("time_range", "endSeconds"), ("tempo", "bpm"),
    ])
    func measuredFactNeedsNumbers(kind: String, key: String) async {
        let harness = ToolHarness()
        let textFact = Self.fact(["kind": kind, "value": "3:03"])
        let refused = await harness.runRaw("show_result_summary", args: Self.args(["facts": [textFact]]))
        #expect(refused.isError)
        #expect(ToolHarness.textOf(refused).contains("missing required field"))
        #expect(ToolHarness.textOf(refused).contains("'\(key)' and no 'value'"))
        #expect(throws: ToolError.self) { try AgentResultSummary.parse(Self.args(["facts": [textFact]])) }
        #expect(throws: ToolError.self) { try AgentResultSummary.parse(Self.args(["facts": [Self.measured(kind, [:])]])) }
    }

    @Test("measured numbers outside their range are refused at the tool boundary")
    func invalidNumbersAreRefused() async {
        let cases: [(String, [String: Any])] = [
            ("duration", ["seconds": -1]), ("duration", ["seconds": 1e300]), ("duration", ["seconds": "183"]),
            ("duration", ["seconds": true]), ("duration", ["seconds": 12, "value": "0:12"]),
            ("tempo", ["bpm": 0]), ("time_range", ["startSeconds": 20, "endSeconds": 10]),
        ]
        let harness = ToolHarness()
        for (kind, numbers) in cases {
            let args = Self.args(["facts": [Self.measured(kind, numbers)]])
            #expect(throws: ToolError.self, "\(kind) \(numbers)") { try AgentResultSummary.parse(args) }
            let result = await harness.runRaw("show_result_summary", args: args)
            #expect(result.isError, "\(kind) \(numbers)")
        }
    }

    @Test("facts stored before the measured kinds keep their text")
    func storedTextFactsStillRender() throws {
        for (kind, value) in [("tempo", "92 BPM (184 × 0.5)"), ("duration", "183.42 s")] {
            let args = Self.args(["facts": [Self.fact(["kind": kind, "value": value])]])
            let stored = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
            #expect(AgentResultSummary.parse(inputJSON: stored)?.facts.first?.displayValue == value)
        }
    }

    @Test("numbers inside free text stay exactly as written", arguments: [
        ("file", "Take 60 s.wav"), ("audio", "Take 60 s.wav"), ("file", "Take_60_s.wav"), ("file", "audio/Take_60_s.wav"),
        ("structure", "Refrain 2–111 s, 120 BPM (240 × 0.5)"),
    ])
    func freeTextIsUntouched(kind: String, value: String) throws {
        let fact = try #require(try AgentResultSummary.parse(Self.args(["facts": [
            Self.fact(["kind": kind, "label": "take_60", "value": value, "note": "from take_60"]),
        ]])).facts.first)
        #expect(fact.value == value)
        #expect(fact.displayValue == value)
        #expect(fact.displayLabel == "take_60")
        #expect(fact.displayNote == "from take_60")
    }

    @Test("the analysis result hands the agent plain wording and leaves out the dormant system analyzer")
    func analysisWordingIsPlain() throws {
        #expect(AnalysisUserText.stage("music_understanding", status: "unavailable") == nil)
        let texts = ["resolved", "review_required", "needs_review"].map { AnalysisUserText.structure(status: $0) }
        #expect(Set(texts).count == 3)
        for stage in ["music_understanding", "neural_beat_grid", "stem_separation", "chord_recognition",
                      "lyrics_input", "lyrics_alignment", "lyrics_recognition", "other"] {
            let text = try #require(AnalysisUserText.stage(stage, status: "failed"))
            #expect(!text.contains("_") && !text.contains("macOS"))
            #expect(text.count <= AgentResultSummary.maxValueLength)
        }
    }

    @Test("the analysis read-back words each finding, keeps partial lyrics apart from failures and leaves the artifact as written")
    func analysisSummaryCarriesUserText() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("analysis-summary-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in ["audio", "analysis"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("synthetic".utf8).write(to: root.appendingPathComponent("audio/song.wav"))
        var artifact: [String: Any] = [
            "recognized_lyrics": ["status": "recognized", "reviewed": false, "text": "Morning light"],
            "bpm": 120, "duration_s": 12, "beats": [0, 0.5, 1], "downbeats": [0, 2],
            "sections": [["index": 0, "start": 0, "end": 12, "label": NSNull(), "source": "librosa"]],
            "structure_resolution": ["status": "review_required"],
            "stage_diagnostics": [
                ["stage": "music_understanding", "status": "unavailable", "detail": "No system analyzer."],
                ["stage": "lyrics_recognition", "status": "degraded", "detail": "Non-lexical annotations were excluded."],
                ["stage": "lyrics_alignment", "status": "failed", "detail": "No match."],
                ["stage": "chord_recognition", "status": "succeeded", "detail": "Measured."],
            ],
        ]
        let url = root.appendingPathComponent("analysis/song.json")
        let bytes = try JSONSerialization.data(withJSONObject: artifact, options: [.sortedKeys])
        try bytes.write(to: url)
        let executor = ToolExecutor(editor: EditorViewModel(agentService: AgentService(refreshBackendStatusOnInit: false)))

        let summary = executor.analysisSummary(dataRoot: root, phase: "analysis")
        let resolution = try #require(summary["structure_resolution"] as? [String: Any])
        #expect(resolution["user_text"] as? String == "Some section starts are estimates; please check them")
        let diagnostics = try #require(summary["stage_diagnostics"] as? [[String: Any]])
        #expect(diagnostics.compactMap { $0["stage"] as? String } == ["lyrics_recognition", "lyrics_alignment"])
        #expect(diagnostics.first?["user_text"] as? String == "The sung words were recognized; some may be inaccurate")
        #expect(diagnostics.first?["detail"] as? String == "Non-lexical annotations were excluded.")
        #expect(diagnostics.last?["user_text"] as? String == "The lyrics could not be matched to the song reliably")
        #expect(AnalysisUserText.stage("lyrics_recognition", status: "failed") == "The sung words could not be recognized")
        #expect(try Data(contentsOf: url) == bytes)

        artifact["recognized_lyrics"] = ["status": "no_vocals_detected", "reviewed": false, "text": ""]
        try JSONSerialization.data(withJSONObject: artifact, options: [.sortedKeys]).write(to: url)
        let silent = try #require(executor.analysisSummary(dataRoot: root, phase: "analysis")["stage_diagnostics"] as? [[String: Any]])
        #expect(silent.first?["user_text"] as? String == "No sung words were recognized")
    }

    @Test("the tool is a presentation tool: no writes, no phase guard, no lineage, always loaded")
    func toolIsPresentationOnly() {
        let tool = ToolName.showResultSummary
        #expect(!tool.isDurableWrite)
        #expect(!tool.isCanonicalArtifactWriter)
        #expect(!tool.usesCurrentPipelinePhase)
        #expect(tool.advancingPhase(args: Self.args()) == nil)
        #expect(!tool.writesPhaseArtifact)
        #expect(ToolDefinitions.core.contains(tool))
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

    @Test("an approval request in the title or a fact is refused; the past tense and stored summaries stay readable")
    func approvalWordingIsRefused() throws {
        for refused in [Self.args(["title": "Brief awaiting approval"]),
                        Self.args(["facts": [Self.fact(["label": "Status", "value": "Approve to continue"])]]),
                        Self.args(["facts": [Self.fact(["note": "approval pending"])]]),
                        Self.args(["title": "Brief not yet approved"]), Self.args(["title": "Brief needs to be approved"])] {
            #expect(throws: ToolError.self) { try AgentResultSummary.parse(refused) }
        }
        for request in ["Approval not recorded", "Awaiting approval", "Ready for approval", "Continue once approval is given",
                        "Approval required", "Brief sign-off", "Please sign this off", "Sign the Brief off", "Brief awaiting your decision"] {
            #expect(AgentResultSummary.requestsApproval(request), "\(request)")
        }
        for result in ["Approval recorded", "Approval complete", "Brief approval was saved", "Brief approved, awaiting assets", "Neon sign turned off", "Awaiting two more clips"] {
            #expect(!AgentResultSummary.requestsApproval(result), "\(result)")
        }
        #expect(try AgentResultSummary.parse(Self.args(["title": "Brief approved"])).title == "Brief approved")
        let stored = #"{"title":"Awaiting approval","outcome":"needs_review","facts":[{"kind":"note","label":"Brief","value":"Ready","state":"ok"}]}"#
        #expect(AgentResultSummary.parse(inputJSON: stored)?.title == "Awaiting approval")
    }
}
