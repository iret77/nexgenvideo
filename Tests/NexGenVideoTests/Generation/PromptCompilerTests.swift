import Foundation
import Testing
import NexGenEngine

@testable import NexGenVideo

@Suite("PromptCompiler — gate")
@MainActor
struct PromptCompilerTests {

    // MARK: Compile → token (composition now runs the engine; see PromptComposerTests for detail)

    @Test func compileMintsAValidTokenOverTheComposedPrompt() async throws {
        let compiled = try await PromptCompiler.compile(
            intent: "an elephant on a beach", modelId: "fal-ai/veo3", modality: .video, editor: nil)
        // Composition is the engine's job; the gate's job is that the returned token validates the
        // returned text for the model. The composed text is longer than the raw intent.
        #expect(!compiled.text.isEmpty)
        #expect(PromptCompiler.validate(
            token: compiled.token,
            text: compiled.text,
            modelId: "fal-ai/veo3",
            binding: compiled.binding
        ))
        #expect(compiled.binding.promptIRSHA256.count == 64)
    }

    @Test func emptyIntentThrows() async {
        await #expect(throws: (any Error).self) {
            _ = try await PromptCompiler.compile(
                intent: "   \n ", modelId: "fal-ai/veo3", modality: .video, editor: nil)
        }
    }

    /// Praise is removed before the model reads the prompt, so an intent of nothing else would send an empty subject.
    @Test func anIntentThatNamesNothingIsRefusedAndAShortOneCompiles() async throws {
        let models: [(String, PromptComposer.Modality)] = [("openai/gpt-image-2", .image), ("fal-ai/veo3", .video)]
        for (model, modality) in models {
            _ = try await PromptCompiler.compile(intent: "a red fox", modelId: model, modality: modality, editor: nil)
            do {
                _ = try await PromptCompiler.compile(intent: "a stunning, cinematic masterpiece", modelId: model, modality: modality, editor: nil)
                Issue.record("\(model) compiled a prompt without a subject")
            } catch let PromptComposer.ComposeError.lintBlocked(code, _) {
                #expect(code == "PROMPT_WITHOUT_SUBJECT")
            }
        }
    }

    @Test func runwayLengthCapIsEnforced() async {
        // A very long intent composes past Runway's 1000-char cap → compile throws.
        let long = String(repeating: "a very long lit description of a lantern-lit hall ", count: 40)
        await #expect(throws: (any Error).self) {
            _ = try await PromptCompiler.compile(
                intent: long, modelId: "runway/gen4.5", modality: .video, editor: nil)
        }
    }

    @Test func tokenIsBoundToModelAndText() async throws {
        let compiled = try await PromptCompiler.compile(
            intent: "a red car on a wet street at night", modelId: "fal-ai/veo3", modality: .video, editor: nil)
        // Different model → invalid; different text → invalid.
        #expect(!PromptCompiler.validate(
            token: compiled.token,
            text: compiled.text,
            modelId: "runway/gen4.5",
            binding: compiled.binding
        ))
        #expect(!PromptCompiler.validate(
            token: compiled.token,
            text: compiled.text + "!",
            modelId: "fal-ai/veo3",
            binding: compiled.binding
        ))
    }

    @Test func lyricsAndStyleAreBoundExactlyAsCompiled() async throws {
        let tools = ToolHarness()
        let model = "fal-ai/elevenlabs/music"
        if !ModelCatalog.shared.audio.contains(where: { $0.id == model }) { ModelCatalog.shared.load(entries: ModelCatalog.launchEntries) }
        let lyrics = "Lanterns over the harbour,\nwe sing until the tide"
        let compiled = try #require(try await tools.runOK("compile_prompt", args: ["intent": "a slow harbour ballad",
            "model": model, "shotId": "none", "lyrics": lyrics, "styleInstructions": "breathy, close"]) as? [String: Any])
        let token = try #require(compiled["compileToken"] as? String), prompt = try #require(compiled["compiledPrompt"] as? String)
        #expect(!prompt.contains("Lanterns over the harbour"))
        func refusal(_ lyrics: String?, _ style: String) async -> String {
            var args: [String: Any] = ["prompt": prompt, "compileToken": token, "model": model, "shotId": "none",
                                       "styleInstructions": style]
            args["lyrics"] = lyrics
            return ToolHarness.textOf(await tools.runRaw("generate_audio", args: args))
        }
        let changed = "differ from the ones its prompt was compiled with"
        #expect(await refusal(lyrics.replacingOccurrences(of: "harbour", with: "harbor"), "breathy, close").contains(changed))
        #expect(await refusal(nil, "breathy, close").contains(changed))
        #expect(await refusal(lyrics, "shouted").contains(changed))
        // The compiled values pass the binding; this model takes no lyrics, so they are refused instead of dropped.
        #expect(await refusal(lyrics, "breathy, close").contains("does not accept lyrics"))
    }

    @Test func rememberedIntentCanBeRecompiledForAUserSelectedModel() async throws {
        let original = try await PromptCompiler.compile(
            intent: "a weathered grey mouse sheriff standing alone in a sun-baked desert town at golden hour",
            modelId: "fal-ai/flux-pro",
            modality: .image,
            editor: nil
        )
        let adapted = try await PromptCompiler.recompile(
            token: original.token,
            text: original.text,
            for: "google/gemini-3-pro-image",
            editor: nil
        )

        #expect(PromptCompiler.validate(
            token: adapted.token,
            text: adapted.text,
            modelId: "google/gemini-3-pro-image",
            binding: adapted.binding
        ))
        #expect(!PromptCompiler.validate(
            token: original.token,
            text: original.text,
            modelId: "google/gemini-3-pro-image"
        ))
    }

    @Test func recompiledAndRememberedPromptsKeepTheHostMedium() async throws {
        let medium = "Storyboard sketch. Wide. Eye level"
        let original = try await PromptCompiler.compile(
            intent: "a lone traveler waiting on a quiet station platform",
            modelId: "fal-ai/flux-pro",
            modality: .image,
            editor: nil,
            medium: medium
        )
        #expect(original.text.contains("Storyboard sketch"))
        let remembered = try #require(PromptCompiler.rememberedRecipe(
            token: original.token, text: original.text, modelId: "fal-ai/flux-pro"))
        #expect(remembered.medium == medium)
        #expect(remembered.style.isEmpty)
        let adapted = try await PromptCompiler.recompile(
            token: original.token,
            text: original.text,
            for: "google/gemini-3-pro-image",
            editor: nil
        )
        #expect(adapted.text.contains("Storyboard sketch"))
    }

    @Test func rememberedPromptTracksTheExactOfferingCompositionMode() async throws {
        let original = try await PromptCompiler.compile(
            intent: "apply a flat cel-shaded western treatment",
            modelId: "runway/gen4.5",
            modality: .video,
            editor: nil,
            preserveCompositionOverride: false
        )
        #expect(PromptCompiler.rememberedCompositionModeMatches(
            token: original.token,
            text: original.text,
            modelId: "runway/gen4.5",
            preserveComposition: false
        ))
        #expect(!PromptCompiler.rememberedCompositionModeMatches(
            token: original.token,
            text: original.text,
            modelId: "runway/gen4.5",
            preserveComposition: true
        ))

        let adapted = try await PromptCompiler.recompile(
            token: original.token,
            text: original.text,
            for: "runway/gen4.5",
            editor: nil,
            preserveCompositionOverride: true
        )
        #expect(PromptCompiler.rememberedCompositionModeMatches(
            token: adapted.token,
            text: adapted.text,
            modelId: "runway/gen4.5",
            preserveComposition: true
        ))
    }

    @Test func tokenIsBoundToProjectShotAndPlanFingerprint() {
        let first = PromptBinding(
            projectKey: "/project-a/pipeline",
            shotId: "s001",
            shotFingerprint: "plan-a"
        )
        let token = PromptCompiler.token(
            for: "compiled",
            modelId: "fal-ai/veo3",
            binding: first
        )
        #expect(PromptCompiler.validate(
            token: token,
            text: "compiled",
            modelId: "fal-ai/veo3",
            binding: first
        ))
        for changed in [
            PromptBinding(
                projectKey: "/project-b/pipeline",
                shotId: "s001",
                shotFingerprint: "plan-a"
            ),
            PromptBinding(
                projectKey: "/project-a/pipeline",
                shotId: "s002",
                shotFingerprint: "plan-a"
            ),
            PromptBinding(
                projectKey: "/project-a/pipeline",
                shotId: "s001",
                shotFingerprint: "plan-b"
            ),
        ] {
            #expect(!PromptCompiler.validate(
                token: token,
                text: "compiled",
                modelId: "fal-ai/veo3",
                binding: changed
            ))
        }
    }

    @Test func tokenIsBoundToPromptDialectVersion() {
        let first = PromptBinding(
            projectKey: "/project-a/pipeline",
            shotId: "s001",
            shotFingerprint: "plan-a",
            promptDialectID: "seedance-2.5",
            promptDialectVersion: 1
        )
        let changed = PromptBinding(
            projectKey: "/project-a/pipeline",
            shotId: "s001",
            shotFingerprint: "plan-a",
            promptDialectID: "seedance-2.5",
            promptDialectVersion: 2
        )
        let token = PromptCompiler.token(
            for: "compiled",
            modelId: "bytedance/seedance-2.5/reference-to-video",
            binding: first
        )

        #expect(!PromptCompiler.validate(
            token: token,
            text: "compiled",
            modelId: "bytedance/seedance-2.5/reference-to-video",
            binding: changed
        ))
    }

    @Test func tokenIsBoundToSerializedPromptIR() {
        let first = PromptBinding(
            projectKey: "/project-a/pipeline",
            shotId: "s001",
            shotFingerprint: "plan-a",
            promptDialectID: "seedance-2.5",
            promptDialectVersion: 1,
            promptIRSHA256: String(repeating: "a", count: 64)
        )
        let changed = first.withPromptIRSHA256(
            String(repeating: "b", count: 64)
        )
        let token = PromptCompiler.token(
            for: "compiled",
            modelId: "bytedance/seedance-2.5/reference-to-video",
            binding: first
        )

        #expect(!PromptCompiler.validate(
            token: token,
            text: "compiled",
            modelId: "bytedance/seedance-2.5/reference-to-video",
            binding: changed
        ))
    }

    @Test func shotBoundImageCompilationRejectsNonGeneratedSourcesBeforeBinding() async throws {
        for sourceMode in [ExecutionSourceModeV1.imported, .aiEnhanced] {
            let projection = try PromptComposerShotTests.projection(sourceMode: sourceMode)
            await #expect(throws: ToolError.self) {
                _ = try await PromptCompiler.compile(
                    intent: "A performer holds a measured opening pose.",
                    modelId: "openai/gpt-image-2",
                    modality: .image,
                    editor: nil,
                    shotId: "s001",
                    shot: projection
                )
            }
        }
        #expect(throws: Never.self) {
            try PromptCompiler.validateImageShotSourceContract(
                sourceMode: .generated
            )
        }
    }

    // MARK: Gate — token mint / validate / enforce (unchanged by the #114 refactor)

    @Test func gateRejectsUncompiledAndFabricatedTokens() async throws {
        // No token at all.
        await #expect(throws: ToolError.self) {
            try await PromptCompiler.enforceGate(args: ["prompt": "raw"], prompt: "raw", modelId: "fal-ai/veo3", modality: .video)
        }
        // Fabricated token.
        await #expect(throws: ToolError.self) {
            try await PromptCompiler.enforceGate(
                args: ["compileToken": "deadbeefdeadbeef"], prompt: "raw", modelId: "fal-ai/veo3", modality: .video)
        }
        // A genuine compile passes the gate for its own text.
        let compiled = try await PromptCompiler.compile(
            intent: "a red car on a wet street at night", modelId: "fal-ai/veo3", modality: .video, editor: nil)
        try await PromptCompiler.enforceGate(
            args: ["compileToken": compiled.token], prompt: compiled.text, modelId: "fal-ai/veo3", modality: .video)
    }

    @Test func gateKeepsTheRequestModalityForAnImageModelOutsideTheSharedCatalog() async throws {
        let model = "fal-ai/flux/schnell"
        try #require(!ModelCatalog.shared.image.contains { $0.id == model })
        let compiled = try await PromptCompiler.compile(
            intent: "a lantern on a quiet harbour wall at dusk", modelId: model, modality: .image, editor: nil)
        try await PromptCompiler.enforceGate(
            args: ["compileToken": compiled.token, "shotId": "none"], prompt: compiled.text, modelId: model, modality: .image)
    }

    @Test func rawPromptRequiresProSetting() async {
        let key = PromptCompiler.rawPromptsDefaultsKey
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }

        UserDefaults.standard.set(false, forKey: key)
        await #expect(throws: ToolError.self) {
            try await PromptCompiler.enforceGate(args: ["rawPrompt": true], prompt: "raw", modelId: "fal-ai/veo3", modality: .video)
        }

        UserDefaults.standard.set(true, forKey: key)
        await #expect(throws: Never.self) {
            try await PromptCompiler.enforceGate(args: ["rawPrompt": true], prompt: "raw", modelId: "fal-ai/veo3", modality: .video)
        }
        await #expect(throws: ToolError.self) {
            try await PromptCompiler.enforceGate(
                args: ["rawPrompt": true, "shotId": "s001"],
                prompt: "raw",
                modelId: "fal-ai/veo3", modality: .video
            )
        }
    }
}
