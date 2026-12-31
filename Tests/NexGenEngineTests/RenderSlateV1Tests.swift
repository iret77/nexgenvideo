import Foundation
import Testing
@testable import NexGenEngine

@Suite("Render Slate (skill rule 11, bible 22e)")
struct RenderSlateV1Tests {
    typealias RenderID = RenderSlateV1.RenderID

    /// The technique A prompt of worked-example §3b, taken from the lint conformance fixtures.
    static func captionSpinePrompt() throws -> String {
        let fixture = try #require(try VideoPromptLintV1Tests.fixtures().first { $0.name == "worked-example-3b-caption-spine" })
        return fixture.prompt
    }

    /// A not-live-checked route in the RECEIPT form `GenerationRouteDeclaration` writes.
    static let runIn = "HF-MCP@2026-12-10 · Higgsfield → MCP → generate_video → Seedance 2.5 · t2v · from reference HF-MCP@2026-12-10 (checked 2026-12-10), not live-checked this session; confirm model and mode before running"

    static func slate(
        prompt: String, authorship: RenderSlateV1.Authorship = .agent,
        settings: [RenderSlateV1.Setting] = [.init(kind: .ratio, value: "16:9"), .init(kind: .resolution, value: "720p"),
                                             .init(kind: .duration, value: "10 s"), .init(kind: .audio, value: "on")],
        lintRules: VideoPromptLintV1.RuleSet = .v3_6_0, musicBleed: Bool = false
    ) throws -> RenderSlateV1 {
        try RenderSlateV1(
            prompt: prompt,
            medium: .video,
            authorship: authorship,
            renderID: RenderID.parse("LIGHTCAT_1A__HF-SD25__T2V__P01"),
            intent: "The wet cat enters the dark lamp room and pushes the lever with its whole body; the lamp ignites",
            crewChoices: .init(
                leftToModel: ["camera composition inside the named shot sizes", "the cut timing around the insert"],
                decidedByCrew: ["shot-size words per beat", "one camera line"]
            ),
            runIn: runIn,
            settings: settings,
            lintRules: lintRules,
            musicBleed: musicBleed,
            inputs: [
                .init(handle: "@cat", what: "cat sheet, wet state", job: "identity only"),
                .init(handle: "@anchor_1A", what: "approved still 1A", job: "exact background and opening composition (reference, not start frame)"),
            ],
            storeIn: "media library",
            handoff: nil
        )
    }

    @Test("Render IDs of the skill's examples parse and print canonically")
    func renderIDGrammar() throws {
        for text in [
            "LIGHTCAT_1A__HF-SD25__T2V__P01",
            "LIGHTCAT_1C__HF-SD25__EXT__P01",
            "LIGHTCAT_cat__HF-NBP__SHEET__P01",
            "LIGHTCAT_cat_wet__HF-NBP__SHEET__P01",
            "LIGHTHOUSE_loc_lamproom__CGPT-GPTI26__PLATE__P02",
            "LIGHTHOUSE_1A__HF-CS4-SD25__T2V__P01",
            "LIGHTHOUSE_1A_vB__FAL-SD25__OMNI__P03",
            "FILM_SQ03_SC12_12A__FLOW-OMNI12__STILL__P10",
        ] {
            #expect(try RenderID.parse(text).description == text)
        }
        let parsed = try RenderID.parse("LIGHTHOUSE_1A_vB__HF-CS4-SD25__EDIT__P12")
        #expect(parsed.project == "LIGHTHOUSE")
        #expect(parsed.subject == "1A")
        #expect(parsed.variant == "B")
        #expect(parsed.platform == .higgsfield)
        #expect(parsed.cinemaStudio)
        #expect(parsed.model == "SD25")
        #expect(parsed.operation == .videoEdit)
        #expect(parsed.revision == 12)
    }

    @Test("Render IDs outside the grammar are rejected")
    func renderIDRejections() {
        for text in [
            "LIGHTCAT_1A__HF-SD25__T2V__P01__TK03",
            "LIGHTCAT_1A__HF-SD25__T2V__P1",
            "LIGHTCAT_1A__HF-SD25__T2V__P00",
            "LIGHTCAT_1A__XX-SD25__T2V__P01",
            "LIGHTCAT_1A__HF-SD2.5__T2V__P01",
            "LIGHTCAT_1A__HF-SD25__I2V__P01",
            "Lightcat_1A__HF-SD25__T2V__P01",
            "LIGHTCAT_1A__FAL-CS4-SD25__T2V__P01",
            "LIGHTCAT__HF-SD25__T2V__P01",
            "LIGHTCAT_1A___HF-SD25__T2V__P01",
        ] {
            #expect(throws: RenderID.GrammarError.self, "\(text)") { try RenderID.parse(text) }
        }
    }

    @Test("project and model tokens are compressed to ASCII capitals and digits")
    func tokens() {
        #expect(RenderID.projectToken(fromTitle: "Lightcat") == "LIGHTCAT")
        #expect(RenderID.projectToken(fromTitle: "Café Noir 2") == "CAFENOIR2")
        #expect(RenderID.projectToken(fromTitle: " — ") == nil)
        #expect(RenderID.modelToken(fromName: "Seedance 2.5") == "SEEDANCE25")
        #expect(RenderID.modelToken(fromName: "GPT Image 2.6") == "GPTIMAGE26")
    }

    @Test("the worked-example slate carries the recomputed Lint row in the contract's row order")
    func workedExampleSlate() throws {
        let prompt = try Self.captionSpinePrompt()
        let slate = try Self.slate(prompt: prompt)
        let expectedRow = VideoPromptLintV1.lint(prompt).lintRow
        #expect(slate.lint?.row == expectedRow)
        #expect(slate.lint?.fails == [])
        #expect(slate.rows.map(\.label) == ["Render ID", "Intent", "Crew choices", "Run in", "Settings", "Lint", "Inputs", "Store in"])
        #expect(slate.settingsRow == "16:9 · 720p · 10 s · audio on")
        #expect(slate.inputsRow.hasPrefix("1. @cat = cat sheet, wet state — identity only · 2. @anchor_1A = "))
        #expect(slate.crewChoices?.row == "Left to the model: camera composition inside the named shot sizes, the cut timing around the insert. Decided by the crew: shot-size words per beat; one camera line.")
        #expect(slate.markdown.contains("| Render ID | `LIGHTCAT_1A__HF-SD25__T2V__P01` |"))
        #expect(slate.runIn == Self.runIn)
        #expect(slate.markdown.contains("| Run in | \(Self.runIn) |"))
        #expect(slate.markdown.contains("| Lint | \(expectedRow) |"))
        try slate.validate(prompt: prompt)
    }

    @Test("a Lint row that the stored prompt does not produce cannot pass")
    func falseLintRowFails() throws {
        let prompt = try Self.captionSpinePrompt()
        let slate = try Self.slate(prompt: prompt)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(slate)) as? [String: Any])
        var lint = try #require(object["lint"] as? [String: Any])
        lint["row"] = (lint["row"] as? String)?.replacingOccurrences(of: "negations 1/1", with: "negations 0/1")
        object["lint"] = lint
        let forged = try JSONDecoder().decode(RenderSlateV1.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(throws: RenderSlateV1.ValidationError.self) { try forged.validate(prompt: prompt) }
        // The genuine slate no longer matches once the prompt bytes change.
        #expect(throws: RenderSlateV1.ValidationError.self) {
            try slate.validate(prompt: prompt.replacingOccurrences(of: "no music.", with: "no music. No rain."))
        }
    }

    @Test("the slate's schema names the lint rules, and a stored slate is recounted by its own")
    func schemaBindsTheLintRules() throws {
        let prompt = """
        Create a 6-second shot on a harbour roof at dusk.
        0–6 s, medium: the pilot folds the map.
        End with the pilot facing the crane.
        No marks on the landing pad. No music.
        """
        let stored = try Self.slate(prompt: prompt, musicBleed: true)
        #expect(stored.schema == "render-slate/v1")
        #expect(stored.lint?.row == VideoPromptLintV1.lint(prompt, musicBleed: true, rules: .v3_6_0).lintRow)
        let decoded = try JSONDecoder().decode(RenderSlateV1.self, from: JSONEncoder().encode(stored))
        try decoded.validate(prompt: prompt)

        // 3.8.2 counts the ban that names no music on its own, so the agent's prompt is refused.
        #expect(throws: RenderSlateV1.ValidationError.self) {
            try Self.slate(prompt: prompt, lintRules: .v3_8_2, musicBleed: true)
        }
        let recorded = try Self.slate(prompt: prompt, authorship: .director, lintRules: .v3_8_2, musicBleed: true)
        #expect(recorded.schema == "render-slate/v2")
        #expect(recorded.lint?.fails == ["negations 2/1"])
        try recorded.validate(prompt: prompt)

        // Neither set of rules reproduces the other's row.
        for (slate, schema) in [(stored, "render-slate/v2"), (recorded, "render-slate/v1"), (stored, "render-slate/v9")] {
            var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(slate)) as? [String: Any])
            object["schema"] = schema
            let relabelled = try JSONDecoder().decode(RenderSlateV1.self, from: JSONSerialization.data(withJSONObject: object))
            #expect(throws: RenderSlateV1.ValidationError.self) { try relabelled.validate(prompt: prompt) }
        }
    }

    @Test("an agent's failing video prompt is never delivered; a director's prompt is recorded with its fails")
    func lintGateBindsTheAgent() throws {
        let failing = """
        Create a 6-second shot on a pier at dawn.
        0–6 s, wide: the fisherman walks 20 m along the pier. No gulls. No boats.
        End with the fisherman at the lamp post.
        """
        let settings: [RenderSlateV1.Setting] = [.init(kind: .duration, value: "6 s")]
        #expect(throws: RenderSlateV1.ValidationError.self) { try Self.slate(prompt: failing, settings: settings) }
        let director = try Self.slate(prompt: failing, authorship: .director, settings: settings)
        #expect(director.lint?.fails == ["negations 2/1", "absolute measures 1/0"])
        try director.validate(prompt: failing)
    }

    @Test("a video prompt never repeats a ratio or resolution setting; the duration is exempt")
    func noDoubleControl() throws {
        let prompt = try Self.captionSpinePrompt()
        let repeated = prompt.replacingOccurrences(of: "on a rainy night.", with: "on a rainy night, 16:9 at 720P.")
        #expect(throws: RenderSlateV1.ValidationError.self) { try Self.slate(prompt: repeated) }
        let director = try Self.slate(prompt: repeated, authorship: .director)
        #expect(director.repeatedSettings(in: repeated).map(\.value) == ["16:9", "720p"])
        #expect(try Self.slate(prompt: prompt).repeatedSettings(in: prompt).isEmpty)
    }

    @Test("a still slate keeps no video Lint row")
    func stillSlate() throws {
        let prompt = "Character reference sheet on a plain neutral grey background, landscape 16:9, three panels."
        let slate = try RenderSlateV1(
            prompt: prompt, medium: .still, authorship: .agent,
            renderID: RenderID.parse("LIGHTCAT_cat__HF-NBP__SHEET__P01"),
            intent: "Cat character sheet, one canonical face", crewChoices: nil, runIn: nil,
            settings: [.init(kind: .ratio, value: "16:9"), .init(kind: .outputCount, value: "1")],
            inputs: [], storeIn: nil, handoff: nil
        )
        #expect(slate.lint == nil)
        #expect(slate.rows.map(\.label) == ["Render ID", "Intent", "Settings"])
        #expect(slate.settingsRow == "16:9 · 1 output")
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(slate)) as? [String: Any])
        object["lint"] = ["row": "words 1", "fails": [String](), "musicBleed": false] as [String: Any]
        let forged = try JSONDecoder().decode(RenderSlateV1.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(throws: RenderSlateV1.ValidationError.self) { try forged.validate(prompt: prompt) }
    }
}
