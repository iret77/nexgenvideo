import Foundation
import Testing
@testable import NexGenEngine

@Suite("Still prompt lint (skill 3.6.0 ch. 24i)")
struct StillPromptLintV1Tests {
    /// The cat sheet order of worked-example §2.
    static let catSheet = """
    Character reference sheet on a plain neutral grey background, landscape 16:9, three panels separated by white gutters. Panel 1 (left): full-body front view, A-pose — a small grey tabby cat with a white chest patch and green eyes, rounded simplified forms, matte fur with soft subsurface scattering. Panel 2 (centre): full-body back view, same pose. Panel 3 (right, largest): close portrait in 3/4 view, neutral expression, mouth closed, slightly oversized expressive eyes, one small notch in the left ear. Even, shadowless neutral studio light; fur matte and low-sheen. All four paws complete and intact. Stylized animated-feature design, NOT photorealistic. Avoid: text, labels, oily highlights, photographic rendering, any recognisable studio or franchise design.
    """

    static let overloaded = """
    Several broken slabs lie on a flat plaza, each slab 2 cm thick, the fountain at 15% of frame width.
    @hero is the courier from the sheet. She carries the parcel.
    @ghost watches from the arch.
    Avoid: people, cars, signs, birds, rain, fog, snow, text, logos, watermarks, lens flare, blur.
    """

    @Test("the worked-example sheet order passes every machine-counted check")
    func workedExampleSheetPasses() {
        let report = StillPromptLintV1.lint(Self.catSheet, wordBudget: 300)
        #expect(report.passes)
        #expect(report.failedChecks.isEmpty)
        #expect(report.result(.budget)?.status == .pass)
        #expect(report.result(.avoidBudget)?.status == .pass)
        #expect(report.result(.measures)?.status == .pass)
        #expect(report.results.map(\.check) == StillPromptLintV1.Check.allCases)
        for check in [StillPromptLintV1.Check.oneStatementPerAxis, .firstMention, .defaultState] {
            #expect(report.result(check)?.status == .read)
        }
        #expect(report.result(.firstMention)?.findings.first?.hasPrefix("opens with: Character reference sheet") == true)
    }

    @Test("quantifiers, an overfull Avoid list, reference roles and measures fail; three fails call for a rewrite")
    func overloadedPromptFails() throws {
        let report = StillPromptLintV1.lint(Self.overloaded, referenceTags: ["hero", "@map"])
        #expect(report.failedChecks == [.quantifiers, .avoidBudget, .referenceRoles, .measures])
        #expect(report.requiresRewrite)
        #expect(report.result(.quantifiers)?.findings.count == 1)
        #expect(report.result(.avoidBudget)?.findings == [
            "12 Avoid entries over the working ceiling of 10: cut the volatile ones first, never the protected world rules",
        ])
        let roles = try #require(report.result(.referenceRoles)?.findings)
        #expect(roles.count == 3)
        #expect(roles.contains { $0.hasPrefix("reference line with 2 sentences") })
        #expect(roles.contains("reference @map has no job in the prompt: write its literal @token"))
        #expect(roles.contains("@ghost is not an attached reference: no tag without a reference"))
        #expect(report.result(.measures)?.findings.count == 2)
        #expect(report.result(.budget)?.status == .read)
    }

    @Test("the measured percent-of-frame exception and the word budget")
    func exceptionAndBudget() {
        let allowed = StillPromptLintV1.lint(Self.overloaded, allowsPercentOfFrame: true)
        #expect(allowed.result(.measures)?.findings.count == 1)
        let tight = StillPromptLintV1.lint(Self.catSheet, wordBudget: 40)
        #expect(tight.result(.budget)?.status == .fail)
        #expect(tight.failedChecks == [.budget])
        #expect(!tight.requiresRewrite)
        let negativeField = StillPromptLintV1.lint(
            Self.catSheet,
            negativeEntries: ["a", "b", "c", "d", "e", "f"]
        )
        #expect(negativeField.result(.avoidBudget)?.status == .fail)
    }
}
