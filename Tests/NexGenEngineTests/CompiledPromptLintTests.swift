import Foundation
import Testing
@testable import NexGenEngine

/// A video prompt compiled for knowledge 3.6.0 passes the native lint in every dialect, and its
/// Render Slate binds an agent without a repeated setting (skill 3.6.0 rules 4 and 11).
@Suite("Compiled 3.6.0 video prompts pass the native lint")
struct CompiledPromptLintTests {
    static let families: [VideoPromptDialectFamilyV1] = [.seedance, .h3, .cameraFirst, .styleFirst, .generic]

    /// Two characters, a motion reference and a voice reference: every scoped reference line the
    /// compiler writes, plus the multi-character binding line.
    static let references = [
        VideoPromptReferenceV1(planIndex: 0, modalityIndex: 1, modality: .image, role: .character,
                               semanticJobID: "identity", assetID: "ari-sheet", entityID: "ari"),
        VideoPromptReferenceV1(planIndex: 1, modalityIndex: 2, modality: .image, role: .character,
                               semanticJobID: "identity", assetID: "bea-sheet", entityID: "bea"),
        VideoPromptReferenceV1(planIndex: 2, modalityIndex: 1, modality: .video, role: .motion,
                               semanticJobID: "motion", assetID: "turn-motion"),
        VideoPromptReferenceV1(planIndex: 3, modalityIndex: 1, modality: .audio, role: .voice,
                               semanticJobID: "voice", assetID: "ari-voice", entityID: "ari"),
    ]

    static let ir = VideoPromptIRV1(
        payload: PromptPayload(
            subject: "Ari turns toward Bea.",
            composition: "medium two-shot",
            style: "restrained live action",
            light: "soft window light",
            negatives: ["text overlays", "watermarks"],
            durationS: 5,
            aspectRatio: "16:9",
            directives: ["Single approved subject action: Ari turns toward Bea."]
        ),
        modeID: "reference-to-video",
        references: CompiledPromptLintTests.references,
        startState: "Ari faces away from Bea.",
        endState: "Ari faces Bea."
    )

    static func dialect(_ family: VideoPromptDialectFamilyV1) -> VideoPromptDialectV1 {
        VideoPromptDialectV1(id: "fixture-\(family.rawValue)", version: 1, family: family, evidence: "fixture")
    }

    static func agentSlate(_ prompt: String) throws -> RenderSlateV1 {
        try RenderSlateV1(
            prompt: prompt, medium: .video, authorship: .agent, renderID: nil,
            intent: "Ari turns toward Bea", crewChoices: nil, runIn: nil,
            settings: [.init(kind: .ratio, value: "16:9"), .init(kind: .resolution, value: "720p"),
                       .init(kind: .duration, value: "5 s"), .init(kind: .audio, value: "on")],
            inputs: [], storeIn: nil, handoff: nil
        )
    }

    @Test("every dialect's 3.6.0 output passes the lint and binds an agent's slate")
    func economyOutputPasses() throws {
        for family in Self.families {
            let prompt = try PromptGenerator.buildVideoPrompt(
                ir: Self.ir, dialect: Self.dialect(family), projection: .unsteered(.v3_6_0)
            )
            let report = VideoPromptLintV1.lint(prompt)
            #expect(report.passes, "\(family): \(report.lintRow)")
            #expect(report.negations <= 1, "\(family): \(report.findings)")
            let slate = try Self.agentSlate(prompt)
            #expect(slate.lint?.fails == [], "\(family)")
        }
    }

    /// The legacy wording of the scoped reference lines adds a prohibition per line. Where the
    /// references do not open the prompt line, the lint counts them as negations; the legacy OUTPUT
    /// line repeats the ratio, which an agent's slate refuses. 3.6.0 output must never regress to it.
    @Test("the legacy wording fails the 3.6.0 gates the economy output passes")
    func legacyWordingFails() throws {
        for family in [VideoPromptDialectFamilyV1.h3, .styleFirst] {
            let legacy = try PromptGenerator.buildVideoPrompt(
                ir: Self.ir, dialect: Self.dialect(family), projection: .legacy
            )
            let report = VideoPromptLintV1.lint(legacy)
            #expect(report.negations > 1, "\(family): \(report.lintRow)")
            #expect(!report.passes, "\(family)")
        }
        let seedance = try PromptGenerator.buildVideoPrompt(
            ir: Self.ir, dialect: Self.dialect(.seedance), projection: .legacy
        )
        #expect(seedance.contains("16:9"))
        #expect(throws: RenderSlateV1.ValidationError.self) { try Self.agentSlate(seedance) }
    }
}
