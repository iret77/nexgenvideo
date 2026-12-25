import Foundation
import Testing
@testable import NexGenEngine

/// Verdicts are read from `finished-prompt-check/verdicts.json`, written before the checks (#1572).
@Suite("Prompt wording")
struct PromptWordingTests {
    private struct Verdicts: Decodable {
        struct Case: Decodable {
            let id: String
            let medium: String
            let prompt: String
            let code: String?
        }

        let cases: [Case]
    }

    @Test func everyPromptGetsItsExpectedVerdict() throws {
        let url = try #require(Bundle.module.url(forResource: "verdicts", withExtension: "json",
                                                 subdirectory: "Fixtures/finished-prompt-check"))
        let cases = try JSONDecoder().decode(Verdicts.self, from: Data(contentsOf: url)).cases
        #expect(cases.count == 84)
        for value in cases {
            let checks = value.medium == "image" ? PromptLinter.WordingCheck.allCases : PromptLinter.WordingCheck.always
            let found = PromptLinter.lintWording(value.prompt, checks: checks).map(\.check.rawValue)
            #expect(found == [value.code].compactMap { $0 }, "\(value.id): \(value.prompt)")
        }
    }

    @Test func aFindingNamesTheExactWordsAndWhatIsUnclear() {
        #expect(PromptLinter.lintWording("Painter's easel: the fox painted\nin rear view, soft light.")
            == [.init(check: .paintedView, passage: "painted in rear view", subject: "from behind")])
        #expect(PromptLinter.lintWording("Dusk light. A poster hangs on the brick wall.")
            == [.init(check: .pictureContent, passage: "A poster hangs on the brick wall.", subject: "poster")])
    }
}
