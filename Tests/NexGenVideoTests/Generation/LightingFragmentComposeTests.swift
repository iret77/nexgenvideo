import Foundation
import Testing
import NexGenEngine
@testable import NexGenVideo

/// Renderability §5b (knowledge 3.6.0) on the host compile path: the Bible's lighting text is the film's one
/// lighting fragment, pasted verbatim into every video prompt; a fragment the compiler would rephrase blocks.
@Suite("prompt compose: knowledge 3.6.0 lighting fragment")
@MainActor
struct LightingFragmentComposeTests {
    private static let fragment = "low warm key from the left, cool rim light from behind, the right side in shadow"

    private static func shot() throws -> Shot {
        let plan = try ShotProductionPlan(
            primaryAction: "the performer raises one hand",
            cameraMovement: .dollyIn,
            narrativeBeat: .reaction,
            renderability: .green
        )
        return try PromptComposerShotTests.shot(height: .eyeLevel, framing: .full, productionPlan: plan)
    }

    /// A project home with a decided technique and an optional Bible lighting text.
    private static func project(lighting: String?) throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("lighting-fragment-\(UUID().uuidString)", isDirectory: true)
        let root = try ProjectScaffold.initProject(home: home, name: "lighting-test")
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
        if let lighting {
            let bible = try Bible(project: "lighting-test", generated: "2026-12-11", generator: "test",
                                  look: LookGuide(lighting: lighting))
            try YAMLArtifactStore(dataRoot: root).save(bible, to: PipelineLayout.bibleFile)
        }
        return home
    }

    private static func compose(_ home: URL, shot: Shot?, lighting: String = "") async throws -> PromptComposer.Composition {
        try await PromptComposer.compose(
            intent: "the performer raises one hand",
            modality: .video,
            modelId: "fal/seedance-2.0",
            projectDir: home,
            lighting: lighting,
            shot: shot.map { PromptComposer.ShotProjection($0) }
        )
    }

    @Test("every video prompt carries the Bible's lighting fragment verbatim, once")
    func fragmentEntersEveryPrompt() async throws {
        // Extra whitespace in the Bible collapses; the words stay exactly as written.
        let home = try Self.project(lighting: "  low warm key from the left,  cool rim light from behind,\n the right side in shadow ")
        defer { try? FileManager.default.removeItem(at: home) }

        let planned = try await Self.compose(home, shot: try Self.shot())
        let free = try await Self.compose(home, shot: nil)
        let repeated = try await Self.compose(home, shot: nil, lighting: Self.fragment)

        for text in [planned.text, free.text, repeated.text] {
            // Technique A (Caption Spine) states the look in its one STYLE line: the style tokens, then the
            // light after "; ", closed as a sentence. It has no separate LIGHTING / COLOR block.
            let styleLines = text.components(separatedBy: "\n").filter { $0.hasPrefix("STYLE: ") }
            #expect(styleLines.count == 1)
            let styleLine = styleLines.first ?? ""
            #expect(styleLine == "STYLE: " + Self.fragment + "." || styleLine.hasSuffix("; " + Self.fragment + "."))
            #expect(!text.contains("LIGHTING / COLOR:"))
            #expect(text.components(separatedBy: Self.fragment).count == 2)
            #expect(ProductionLightingFragmentV1.shotsMissingVerbatimFragment(
                fragment: Self.fragment, promptsByShotID: ["shot": text]).isEmpty)
        }
        #expect(repeated.text == free.text)
    }

    @Test("a different free lighting request and a fragment the compiler would rephrase both block")
    func rephrasedLightingBlocks() async throws {
        let home = try Self.project(lighting: Self.fragment)
        defer { try? FileManager.default.removeItem(at: home) }
        do {
            _ = try await Self.compose(home, shot: nil, lighting: "bright soft daylight everywhere")
            Issue.record("A free request may repeat the film's lighting fragment but never replace it.")
        } catch PromptComposer.ComposeError.lintBlocked(let code, _) {
            #expect(code == "LIGHTING_FRAGMENT_CONFLICT")
        }

        let slop = try Self.project(lighting: "cinematic low key from the left")
        defer { try? FileManager.default.removeItem(at: slop) }
        do {
            _ = try await Self.compose(slop, shot: try Self.shot())
            Issue.record("The compiler strips \"cinematic\", so the fragment cannot reach the prompt verbatim.")
        } catch PromptComposer.ComposeError.lintBlocked(let code, _) {
            #expect(code == "LIGHTING_FRAGMENT_NOT_VERBATIM")
        }
    }

    @Test("changing the lighting fragment stales every compiled prompt")
    func fragmentChangeStalesTheCompile() async throws {
        let first = try Self.project(lighting: Self.fragment)
        defer { try? FileManager.default.removeItem(at: first) }
        let second = try Self.project(lighting: "hard noon key from above, deep shadow under the brim")
        defer { try? FileManager.default.removeItem(at: second) }
        let unlit = try Self.project(lighting: nil)
        defer { try? FileManager.default.removeItem(at: unlit) }

        let firstInputs = try await PromptComposer.inputFingerprint(projectDir: first)
        let secondInputs = try await PromptComposer.inputFingerprint(projectDir: second)
        let unlitInputs = try await PromptComposer.inputFingerprint(projectDir: unlit)
        #expect(Set([firstInputs, secondInputs, unlitInputs]).count == 3)
    }
}
