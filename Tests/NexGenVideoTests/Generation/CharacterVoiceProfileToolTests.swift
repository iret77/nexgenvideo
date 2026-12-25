import Foundation
import NexGenEngine
import Testing

@testable import NexGenVideo

@Suite("generate_audio keeps a character's voice profile")
struct CharacterVoiceProfileToolTests {
    @MainActor
    @Test func aLineForTheSameCharacterReusesTheRecordedStability() throws {
        let root = try project()
        let speech = model(offers: [ProviderOffer(provider: .elevenlabs, providerRef: "fixture")])

        let first = try #require(try ToolExecutor.characterVoice(
            ["voiceCharacterId": "anna", "voiceStability": 0.3, "voice": "Rachel"], model: speech, dataRoot: root))
        #expect(first.stability == 0.3)
        #expect(try CharacterVoiceProfileStoreV1.load(dataRoot: root).profile(for: "anna")
            == CharacterVoiceProfileV1(characterID: "anna", voice: "Rachel", stability: 0.3))

        let later = try #require(try ToolExecutor.characterVoice(["voiceCharacterId": "anna"], model: speech, dataRoot: root))
        #expect(later.stability == 0.3)
        #expect(later.voice == "Rachel")
        #expect(try ToolExecutor.characterVoice([:], model: speech, dataRoot: root) == nil)
    }

    @MainActor
    @Test func characterVoicesNeedAProjectAnElevenLabsVoiceAndABibleCharacter() throws {
        let speech = model(offers: [ProviderOffer(provider: .elevenlabs, providerRef: "fixture")])
        let root = try project()
        #expect(throws: ToolError.self) {
            try ToolExecutor.characterVoice(["voiceCharacterId": "anna"],
                model: model(offers: [ProviderOffer(provider: .fal, providerRef: "fixture")]), dataRoot: root)
        }
        #expect(throws: ToolError.self) {
            try ToolExecutor.characterVoice(["voiceCharacterId": "ghost", "voiceStability": 0.3], model: speech, dataRoot: root)
        }
        #expect(throws: ToolError.self) {
            try ToolExecutor.characterVoice(["voiceCharacterId": "anna"], model: speech, dataRoot: nil)
        }
        try FileManager.default.removeItem(at: root.appendingPathComponent(ProductionKnowledgePinV1.filename))
        #expect(throws: ProductionKnowledgeErrorV1.missingResource(ProductionKnowledgePinV1.filename)) {
            try ToolExecutor.characterVoice(["voiceCharacterId": "anna", "voiceStability": 0.3], model: speech, dataRoot: root)
        }
    }

    private func project() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-profile-tool-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bible = try Bible(project: "fixture", generated: "2026-12-11", generator: "test",
            characters: [try Character(id: "anna", name: "Anna", visualPrompt: "A woman in a grey coat.",
                                       referenceImages: ["bible/anna.png"])])
        try YAMLArtifactStore(dataRoot: root).save(bible, to: PipelineLayout.bibleFile)
        try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: root)
        return root
    }

    private func model(offers: [ProviderOffer]) -> AudioModelConfig {
        let caps = AudioCaps(category: "tts", voices: nil, defaultVoice: nil, supportsLyrics: false,
            supportsInstrumental: false, supportsStyleInstructions: false, durations: nil, minPromptLength: 1,
            inputs: ["text"], promptLabel: nil, minSeconds: nil, maxSeconds: nil)
        return AudioModelConfig(entry: CatalogEntry(id: "fixture-speech", kind: .audio, displayName: "Speech fixture",
            allowedEndpoints: ["fixture-speech"], responseShape: .audio, uiCapabilities: .audio(caps), offers: offers), caps: caps)
    }
}
