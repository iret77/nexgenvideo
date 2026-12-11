import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Agent instructions for 3.6.0 creative authority")
struct AgentInstructionsCreativeAuthorityTests {
    private let language = AgentInterfaceLanguage(identifier: "en", displayName: "English")

    @Test("3.6.0 adds beat authorship, voice stability and the failure classes after their 3.1.1 anchors")
    func currentManualCarriesAuthorityText() {
        let legacy = AgentInstructions.serverInstructions(language: language)
        let manual = AgentInstructions.serverInstructions(language: language, knowledgeRevision: .v3_6_0)
        let additions = [
            (AgentInstructions.legacyTreatmentPathEnd, AgentInstructions.storyAuthorship),
            (AgentInstructions.legacyTextToSpeechDelivery, AgentInstructions.voiceStability),
            (AgentInstructions.legacyConditioningEnd, AgentInstructions.failureClasses),
        ]
        for (anchor, text) in additions {
            #expect(legacy.components(separatedBy: anchor).count == 2)
            #expect(!legacy.contains(text))
            #expect(manual.components(separatedBy: anchor + "\n" + text).count == 2)
        }
        #expect(manual.contains("`beatAuthors`"))
        #expect(manual.contains("`directorQuote` copied word for word"))
        #expect(manual.contains("`voiceCharacterId`"))
        #expect(manual.contains("bible/voice-profiles.v1.json"))
        #expect(manual.contains("`subtle_acting`"))
        #expect(manual.contains("`empty_vehicle_or_room`"))
    }

    @Test("a 3.1.1 project keeps the manual byte for byte, without the 3.6.0 authority text")
    func legacyManualHasNoAuthorityText() {
        let legacy = AgentInstructions.serverInstructions(language: language)
        #expect(AgentInstructions.serverInstructions(language: language, knowledgeRevision: .v3_1_1) == legacy)
        for text in ["beatAuthors", "voiceCharacterId", "subtle_acting", "empty_vehicle_or_room"] {
            #expect(!legacy.contains(text))
        }
    }
}
