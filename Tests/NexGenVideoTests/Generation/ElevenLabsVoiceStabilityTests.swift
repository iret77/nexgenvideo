import Foundation
import Testing

@testable import NexGenVideo

@Suite("ElevenLabs voice stability")
struct ElevenLabsVoiceStabilityTests {
    @Test func noDirectorChoiceSendsNoVoiceSettings() throws {
        let body = try ElevenLabsClient.textToSpeechBody(text: "Hello", modelID: "eleven_v3", stability: nil)
        #expect(Set(body.keys) == ["text", "model_id"])
        #expect(body["text"] as? String == "Hello")
        #expect(body["model_id"] as? String == "eleven_v3")
    }

    @Test func directorChoiceIsSentAsGiven() throws {
        let body = try ElevenLabsClient.textToSpeechBody(text: "Hello", modelID: "eleven_v3", stability: 0.25)
        let settings = try #require(body["voice_settings"] as? [String: Double])
        #expect(settings == ["stability": 0.25])
    }

    @Test func nonFiniteStabilityIsRejected() {
        #expect(throws: GenerationBackendError.self) {
            try ElevenLabsClient.textToSpeechBody(text: "Hello", modelID: "eleven_v3", stability: .nan)
        }
    }

    @MainActor
    @Test func theToolAcceptsStabilityOnlyForElevenLabsSpeech() throws {
        func model(_ id: String, category: String, offers: [ProviderOffer]) -> AudioModelConfig {
            let caps = AudioCaps(category: category, voices: nil, defaultVoice: nil, supportsLyrics: false,
                supportsInstrumental: false, supportsStyleInstructions: false, durations: nil, minPromptLength: 1,
                inputs: ["text"], promptLabel: nil, minSeconds: nil, maxSeconds: nil)
            return AudioModelConfig(entry: CatalogEntry(id: id, kind: .audio, displayName: id, allowedEndpoints: [id],
                responseShape: .audio, uiCapabilities: .audio(caps), offers: offers), caps: caps)
        }
        let speech = model("fixture-eleven-speech", category: "tts",
            offers: [ProviderOffer(provider: .elevenlabs, providerRef: "fixture"), ProviderOffer(provider: .fal, providerRef: "fixture")])
        let otherSpeech = model("fixture-other-speech", category: "tts", offers: [ProviderOffer(provider: .fal, providerRef: "fixture")])
        let elevenMusic = model("fixture-eleven-music", category: "music",
            offers: [ProviderOffer(provider: .elevenlabs, providerRef: "fixture")])

        #expect(try ToolExecutor.voiceStability([:], model: speech) == nil)
        #expect(try ToolExecutor.voiceStability(["voiceStability": 0.25], model: speech) == 0.25)
        #expect(throws: ToolError.self) { try ToolExecutor.voiceStability(["voiceStability": 0.25], model: otherSpeech) }
        #expect(throws: ToolError.self) { try ToolExecutor.voiceStability(["voiceStability": 0.25], model: elevenMusic) }
        #expect(throws: ToolError.self) { try ToolExecutor.voiceStability(["voiceStability": "steady"], model: speech) }
    }

    @MainActor
    @Test func aReviewedPackageKeepsTheDirectorsStabilityAndOmitsItOtherwise() async throws {
        let caps = AudioCaps(category: "music", voices: nil, defaultVoice: nil,
            supportsLyrics: true, supportsInstrumental: false, supportsStyleInstructions: true,
            durations: [8], minPromptLength: 1, inputs: ["text"], promptLabel: nil, minSeconds: 8, maxSeconds: 8)
        let entry = CatalogEntry(id: "fixture-audio-stability", kind: .audio, displayName: "Audio stability fixture",
            allowedEndpoints: [], responseShape: .audio, uiCapabilities: .audio(caps))
        let model = AudioModelConfig(entry: entry, caps: caps)
        func package(stability: Double?) async throws -> GenerationPackageV1 {
            let editor = EditorViewModel()
            let target = ResolvedGenerationTarget(modelId: model.id, provider: .fal, endpoint: model.id, binding: nil)
            let request = GenerationRequest(modality: .audio, modelId: model.id, intent: "A quiet original melody",
                durationSeconds: 8, placement: .mediaLibrary(folderId: nil), origin: .panel, target: target,
                submission: .audio { prompt in
                    .make(genInput: .init(prompt: prompt, model: model.id, duration: 8, aspectRatio: ""), model: model,
                        params: .init(prompt: prompt, voice: nil, lyrics: "words", styleInstructions: "quiet",
                            instrumental: false, durationSeconds: 8, voiceStability: stability))
                })
            let generation = try await GenerationController.prepare(request, editor: editor).get()
            return try await GenerationController.prepareReviewPackage(generation, editor: editor,
                quoteLoader: { _, _ in GenerationPackageFixture.money() })
        }

        let chosen = try await package(stability: 0.25)
        guard case .audio(let restored) = try chosen.restoreParameters().parameters else {
            Issue.record("Expected restored audio parameters"); return
        }
        #expect(restored.voiceStability == 0.25)

        let unset = try await package(stability: nil)
        #expect(!unset.payload.requestParametersJSON.contains("voiceStability"))
        guard case .audio(let restoredUnset) = try unset.restoreParameters().parameters else {
            Issue.record("Expected restored audio parameters"); return
        }
        #expect(restoredUnset.voiceStability == nil)
    }
}
