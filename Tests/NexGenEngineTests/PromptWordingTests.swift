import Foundation
import Testing
@testable import NexGenEngine

/// Verdicts are read from `finished-prompt-check/verdicts.json`, each written before its rule (#1572).
@Suite("Prompt wording")
struct PromptWordingTests {
    private struct Verdicts: Decodable {
        struct Case: Decodable {
            let id: String
            let medium: String
            let prompt: String
            let code: String?
            /// The rule cannot decide: a reading task, never a refusal.
            let reading: Bool?
        }

        let cases: [Case]
    }

    @Test func everyPromptGetsItsExpectedVerdict() throws {
        let url = try #require(Bundle.module.url(forResource: "verdicts", withExtension: "json",
                                                 subdirectory: "Fixtures/finished-prompt-check"))
        let cases = try JSONDecoder().decode(Verdicts.self, from: Data(contentsOf: url)).cases
        #expect(cases.count == 225)
        for value in cases {
            let checks = value.medium == "image" ? PromptLinter.WordingCheck.allCases : PromptLinter.WordingCheck.always
            let found = PromptLinter.lintWording(value.prompt, checks: checks)
            #expect(found.map(\.check.rawValue) == [value.code].compactMap { $0 }, "\(value.id): \(value.prompt)")
            #expect(found.allSatisfy { $0.isCertain == (value.reading != true) }, "\(value.id): \(value.prompt)")
        }
    }

    @Test func aFindingNamesTheExactWordsAndWhatIsUnclear() {
        #expect(PromptLinter.lintWording("Painter's easel: the fox painted\nin rear view, soft light.")
            == [.init(check: .paintedView, passage: "painted in rear view", subject: "from behind")])
        #expect(PromptLinter.lintWording("Dusk light. A poster hangs on the brick wall.")
            == [.init(check: .pictureContent, passage: "A poster hangs on the brick wall.", subject: "poster")])
        #expect(PromptLinter.lintWording("The fox sketched from its left side.")
            == [.init(check: .paintedView, passage: "sketched from its left", subject: "from the left")])
        #expect(PromptLinter.lintWording("From behind, draw Mia at the window.")
            == [.init(check: .paintedView, passage: "From behind, draw Mia", subject: "from behind")])
        #expect(PromptLinter.lintWording("Draw a side view of the car.")
            == [.init(check: .paintedView, passage: "Draw a side view", subject: "in side view")])
    }

    /// "Paint" is right when something painted is meant to be seen, so without a view it is a question, never a refusal.
    @Test func anOrderToPaintWithoutAViewIsAQuestion() {
        #expect(PromptLinter.lintWording("Night street. Paint the wall blue, soft light.")
            == [.init(check: .paintedView, passage: "Paint the wall blue, soft light", isCertain: false)])
    }

    @Test func aGermanOrderToPaintAViewIsFoundToo() {
        for (text, passage, view) in [("Male den Fuchs von hinten.", "Male den Fuchs von hinten", "from behind"),
                                      ("Der Fuchs, von oben gezeichnet.", "von oben gezeichnet", "from above")] {
            #expect(PromptLinter.lintWording(text, checks: [.paintedView])
                == [.init(check: .paintedView, passage: passage, subject: view)])
        }
        for text in ["Mal sie von hinten.", "Bitte mal sie schräg von hinten.", "Zeichne sie im Profil.", "Rendere sie von hinten.",
                     "Render sie von hinten.", "Male sie von links.", "Zeichne sie von rechts."] {
            #expect(PromptLinter.lintWording(text, checks: [.paintedView]).map(\.isCertain) == [true], "\(text)")
        }
        for text in ["Wir sehen den Fuchs von hinten.", "Zeig sie mal von hinten.", "Zeig sie bitte mal von hinten.",
                     "Kannst du sie bitte mal von hinten zeigen?", "Male den Raum mit Licht von links.", "Zeig mal die Frau von hinten.",
                     "Male die Szene so, dass man sie von hinten sieht."] {
            #expect(PromptLinter.lintWording(text, checks: [.paintedView]).isEmpty, "\(text)")
        }
    }
}
