import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Agent instructions for 3.6.0 creative authority")
struct AgentInstructionsCreativeAuthorityTests {
    private let language = AgentInterfaceLanguage(identifier: "en", displayName: "English")

    @Test("beat authorship, voice stability and the failure classes follow the rules they extend")
    func manualCarriesAuthorityText() {
        let manual = AgentInstructions.serverInstructions(language: language)
        let additions = [
            ("to choose; never ask them to upload or write the treatment.", AgentInstructions.storyAuthorship),
            ("some models accept `styleInstructions` for delivery (e.g. \"warm and slow\").", AgentInstructions.voiceStability),
            ("Never place a reference anchor in a first-frame slot or mix native extension with frame input.",
             AgentInstructions.failureClasses),
        ]
        for (anchor, text) in additions {
            #expect(manual.components(separatedBy: anchor + "\n" + text).count == 2)
        }
        #expect(manual.contains("`beatAuthors`"))
        #expect(manual.contains("`directorQuote` copied word for word"))
        #expect(manual.contains("`voiceCharacterId`"))
        #expect(manual.contains("bible/voice-profiles.v1.json"))
        #expect(manual.contains("`subtle_acting`"))
        #expect(manual.contains("`empty_vehicle_or_room`"))
    }
}
