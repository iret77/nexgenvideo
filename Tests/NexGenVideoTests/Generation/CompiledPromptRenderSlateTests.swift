import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// The host's 3.6.0 compile output through the native lint, and the Render Slate facts the compile
/// leaves: Crew choices from the steering, the prompt-package revision from the production store.
@Suite("3.6.0 compile output: native lint and Render Slate facts")
@MainActor
struct CompiledPromptRenderSlateTests {
    static let modelID = "fal/seedance-2.0"
    static let projectID = "compiled-slate-test"

    static func project() throws -> (home: URL, root: URL) {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("compiled-slate-\(UUID().uuidString)", isDirectory: true)
        let root = try ProjectScaffold.initProject(home: home, name: projectID)
        try ProductionTechniqueStoreV1.record(
            technique: .captionSpine,
            status: .confirmed,
            recommended: .captionSpine,
            reason: "One steered axis at most.",
            phase: "brief",
            answer: .init(
                sectionID: "production_technique",
                question: "Which prompting technique?",
                optionIDs: ["A", "B", "C"],
                selectedOptionIDs: [ProductionTechniqueV1.captionSpine.rawValue],
                answer: ProductionTechniqueV1.captionSpine.title
            ),
            dataRoot: root
        )
        return (home, root)
    }

    static func compose(
        action: String, home: URL, steering: [PromptSteeringV1] = []
    ) async throws -> PromptComposer.Composition {
        try await PromptComposer.compose(
            intent: action,
            modality: .video,
            modelId: modelID,
            projectDir: home,
            shot: try PromptComposerShotTests.projection(action: action, movement: .dollyIn),
            steering: steering
        )
    }

    static func slate(_ prompt: String, authorship: RenderSlateV1.Authorship) throws -> RenderSlateV1 {
        try RenderSlateV1(
            prompt: prompt, medium: .video, authorship: authorship, renderID: nil,
            intent: "fixture", crewChoices: nil, runIn: nil,
            settings: [.init(kind: .ratio, value: "16:9"), .init(kind: .resolution, value: "720p")],
            inputs: [], storeIn: nil, handoff: nil
        )
    }

    static func binding(_ composition: PromptComposer.Composition) throws -> PromptBinding {
        PromptBinding(
            projectKey: projectID, shotId: "none", shotFingerprint: "none",
            promptDialectID: "seedance", promptDialectVersion: 1,
            promptIRSHA256: try #require(composition.sourceIRSHA256),
            projectionSHA256: try ProductionCompiledPromptStore.projectionSHA256(composition.projection)
        )
    }

    static func record(_ composition: PromptComposer.Composition, root: URL) throws -> CanonicalArtifactReferenceV1 {
        let compiled = CompiledPrompt(
            text: composition.text, token: "compiled-slate", notes: [], binding: try binding(composition),
            sourceIRData: composition.sourceIRData, projection: composition.projection
        )
        return try ProductionCompiledPromptStore.record(
            compiled, modelID: modelID, modality: "video", projectID: projectID, dataRoot: root
        )
    }

    @Test("a real 3.6.0 compile passes the lint; a measure in the approved action turns it red")
    func realCompileOutputThroughTheLint() async throws {
        let (home, _) = try Self.project()
        defer { try? FileManager.default.removeItem(at: home) }

        let clean = try await Self.compose(action: "the performer raises one hand", home: home)
        let report = VideoPromptLintV1.lint(clean.text)
        #expect(report.passes, "\(report.lintRow)")
        #expect(!clean.text.contains("OUTPUT:"))
        #expect(try Self.slate(clean.text, authorship: .agent).lint?.fails == [])

        let measured = try await Self.compose(action: "the performer walks three metres to the door", home: home)
        let failing = VideoPromptLintV1.lint(measured.text)
        #expect(failing.absoluteMeasures > 0, "\(failing.lintRow)")
        #expect(!failing.passes)
        #expect(throws: RenderSlateV1.ValidationError.self) { try Self.slate(measured.text, authorship: .agent) }
        #expect(try Self.slate(measured.text, authorship: .director).lint?.fails.isEmpty == false)
    }

    @Test("the store numbers prompt packages per shot and model; the facts carry P and the steering")
    func promptRevisionAndCrewChoices() async throws {
        let (home, root) = try Self.project()
        defer { try? FileManager.default.removeItem(at: home) }
        let camera = PromptSteeringV1(axis: .camera, reason: .deliberateLook, basis: "The push-in carries the reveal.")
        let first = try await Self.compose(action: "the performer raises one hand", home: home)
        let second = try await Self.compose(action: "the performer lowers one hand", home: home, steering: [camera])

        let firstReference = try Self.record(first, root: root)
        _ = try Self.record(second, root: root)
        #expect(try Self.record(first, root: root) == firstReference)

        let firstRecord = try #require(try ProductionCompiledPromptStore.recorded(
            binding: Self.binding(first), modelID: Self.modelID, text: first.text, dataRoot: root))
        let secondRecord = try #require(try ProductionCompiledPromptStore.recorded(
            binding: Self.binding(second), modelID: Self.modelID, text: second.text, dataRoot: root))
        #expect(firstRecord.schema == ProductionCompiledPromptStore.videoSchema)
        #expect(firstRecord.promptRevision == 1)
        #expect(secondRecord.promptRevision == 2)
        #expect(secondRecord.steering == [camera])

        let facts = RenderSlateCompileFactsV1.compiledVideo(
            intent: "the performer lowers one hand\nwith a second line", steering: secondRecord.steering, record: secondRecord,
            musicBleed: false
        )
        #expect(facts.promptRevision == 2)
        #expect(facts.intent == "the performer lowers one hand")
        #expect(facts.crewChoices == RenderSlateV1.CrewChoices(
            leftToModel: ["the continuity locks", "the match-action cue", "the rescue cut"],
            decidedByCrew: ["the camera line (deliberate look: The push-in carries the reveal.)"]
        ))

        let container = RenderSlateCompileFactsV1.compiledVideo(
            intent: "raise", steering: [], record: nil, musicBleed: false, cameraDuty: true)
        #expect(container.crewChoices?.leftToModel.contains("the camera line") == false)
        #expect(container.crewChoices?.decidedByCrew == ["the camera line (approved camera, required by the model)"])
        let steeredContainer = RenderSlateCompileFactsV1.compiledVideo(
            intent: "raise", steering: [camera], record: nil, musicBleed: false, cameraDuty: true)
        #expect(steeredContainer.crewChoices == facts.crewChoices)

        let raw = RenderSlateCompileFactsV1.compiledVideo(intent: "raw", steering: nil, record: nil, musicBleed: false)
        #expect(raw.crewChoices == nil)
        #expect(raw.promptRevision == nil)
    }
}
