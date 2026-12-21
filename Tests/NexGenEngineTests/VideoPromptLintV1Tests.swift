import Foundation
import Testing
@testable import NexGenEngine

/// The native video lint against the conformance fixtures. `scripts/test_lint_prompt_conformance.py`
/// checks the same fixtures against the conserved `lint_prompt.py` of skill 3.6.0 and 3.8.2, so a pass
/// here means the native report equals the script's report.
@Suite("Video prompt lint (seven measures of skill 3.6.0 and 3.8.2)")
struct VideoPromptLintV1Tests {
    struct Fixture: Decodable {
        struct Expected: Decodable {
            let technique: String
            let words: Int
            let negations: Int
            let music_bleed: Bool
            let music_statements: Int
            let numerals_outside_tc: Int
            let absolute_measures: Int
            let double_mention_candidates: Int
            let timeline: String
            let duration: Int?
            let fails: [String]
            let findings: [[String]]
            let lint_row: String
            let review_required: Bool?
        }

        let name: String
        let prompt: String
        let music_bleed: Bool
        let expected: Expected
        /// The script's `Result:` line (3.8 fixtures only).
        let result: String?
    }

    struct FixtureFile: Decodable {
        let schema: String
        let cases: [Fixture]
    }

    static func fixtures(_ rules: VideoPromptLintV1.RuleSet = .v3_6_0) throws -> [Fixture] {
        let folder = rules == .v3_8_2 ? "Fixtures/lint-prompt-3.8" : "Fixtures/lint-prompt-3.6"
        let url = try #require(
            Bundle.module.url(forResource: "conformance", withExtension: "json", subdirectory: folder),
            "conformance.json not found in the test bundle"
        )
        let file = try JSONDecoder().decode(FixtureFile.self, from: Data(contentsOf: url))
        #expect(file.schema == "lint-prompt-conformance/v1")
        return file.cases
    }

    @Test("every fixture prompt yields the conserved script's report", arguments: VideoPromptLintV1.RuleSet.allCases)
    func conformance(rules: VideoPromptLintV1.RuleSet) throws {
        let fixtures = try Self.fixtures(rules)
        #expect(fixtures.count >= 13)
        for fixture in fixtures {
            let report = VideoPromptLintV1.lint(fixture.prompt, musicBleed: fixture.music_bleed, rules: rules)
            let expected = fixture.expected
            #expect(report.technique.rawValue == expected.technique, "\(fixture.name)")
            #expect(report.words == expected.words, "\(fixture.name)")
            #expect(report.negations == expected.negations, "\(fixture.name)")
            #expect(report.musicBleed == expected.music_bleed, "\(fixture.name)")
            #expect(report.musicStatements == expected.music_statements, "\(fixture.name)")
            #expect(report.numeralsOutsideTC == expected.numerals_outside_tc, "\(fixture.name)")
            #expect(report.absoluteMeasures == expected.absolute_measures, "\(fixture.name)")
            #expect(report.doubleMentionCandidates == expected.double_mention_candidates, "\(fixture.name)")
            #expect(report.timeline == expected.timeline, "\(fixture.name)")
            #expect(report.duration == expected.duration, "\(fixture.name)")
            #expect(report.fails == expected.fails, "\(fixture.name)")
            #expect(report.findings.map { [$0.measure, $0.sentence] } == expected.findings, "\(fixture.name)")
            #expect(report.lintRow == expected.lint_row, "\(fixture.name)")
            #expect(rules.requiresReview == (expected.review_required ?? false), "\(fixture.name)")
            if rules == .v3_8_2 { #expect(rules.result(of: report) == fixture.result, "\(fixture.name)") }
        }
    }

    @Test("the rule set follows the project's pin, and a call without one keeps the 3.6.0 counts")
    func ruleSetFollowsTheRevision() throws {
        #expect(VideoPromptLintV1.RuleSet(revision: .v3_1_1) == .v3_6_0)
        #expect(VideoPromptLintV1.RuleSet(revision: .v3_6_0) == .v3_6_0)
        #expect(VideoPromptLintV1.RuleSet(revision: .v3_8_2) == .v3_8_2)

        let fixture = try #require(try Self.fixtures(.v3_8_2).first { $0.name == "pad-is-no-music-alone" })
        #expect(VideoPromptLintV1.lint(fixture.prompt, musicBleed: true).passes)
        #expect(!VideoPromptLintV1.lint(fixture.prompt, musicBleed: true, rules: .v3_8_2).passes)
        #expect(VideoPromptLintV1.mentionsMusic("steps on the landing pad"))
        #expect(!VideoPromptLintV1.mentionsMusic("steps on the landing pad", rules: .v3_8_2))
        #expect(VideoPromptLintV1.mentionsMusic("an ambient pad swells", rules: .v3_8_2))
    }

    @Test("delivery is gated exactly on negations above 1, absolute measures above 0 and a broken timeline")
    func gateFollowsTheMachineCountedMeasures() throws {
        for fixture in try Self.fixtures() {
            let report = VideoPromptLintV1.lint(fixture.prompt, musicBleed: fixture.music_bleed)
            let brokenTimeline = !fixture.expected.fails.filter { $0.hasPrefix("beats: ") }.isEmpty
            let mustFail = report.negations > 1 || report.absoluteMeasures > 0 || brokenTimeline
            #expect(report.passes == !mustFail, "\(fixture.name)")
            if mustFail {
                #expect(throws: VideoPromptLintV1.LintFailure.self) { try report.requireDeliverable() }
            } else {
                try report.requireDeliverable()
            }
        }
    }

    @Test("CHECK measures never fail a prompt")
    func checkMeasuresDoNotGate() {
        let prompt = """
        Create a 4-second shot in a dim studio at night.
        0–4 s, medium: the dancer turns once under a 3200K lamp; the dancer turns once under a 3200K lamp.
        End with the dancer still.
        """
        let report = VideoPromptLintV1.lint(prompt)
        #expect(report.numeralsOutsideTC == 2)
        #expect(report.negations == 0)
        #expect(report.absoluteMeasures == 0)
        #expect(report.timeline == "consecutive, 1 beats, 4 s")
        #expect(report.passes)
    }

    @Test("Python line, whitespace and word rules hold on non-ASCII text")
    func pythonTextParity() {
        #expect(PythonText.splitLines("a\r\nb\rc\nd\u{2028}e\u{85}f\n") == ["a", "b", "c", "d", "e", "f"])
        #expect(PythonText.splitLines("a\n\nb\n") == ["a", "", "b"])
        #expect(PythonText.splitLines("") == [])
        #expect(PythonText.strip("\u{3000}\u{a0} x y \u{1f}") == "x y")
        #expect(PythonText.split(" a\u{2003}b\t\tc ") == ["a", "b", "c"])
        #expect(VideoPromptLintV1.words("— – · Straße ٣ _ x_") == 3)
        #expect(VideoPromptLintV1.normalise("Le Café, ÉTÉ — 3D!") == "le café été 3d")
        #expect(VideoPromptLintV1.toSeconds("1:30") == 90)
        #expect(VideoPromptLintV1.fmt(4.0) == "4")
        #expect(VideoPromptLintV1.fmt(7.5) == "7.5")
    }
}
