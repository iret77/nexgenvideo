import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Agent instructions per knowledge revision")
struct AgentInstructionsKnowledgeRevisionTests {
    private let language = AgentInterfaceLanguage(identifier: "en", displayName: "English")

    @Test("a 3.1.1 project and a session without a project keep the manual byte for byte")
    func legacyManualUnchanged() {
        let manual = AgentInstructions.serverInstructions(language: language)
        #expect(AgentInstructions.serverInstructions(language: language, knowledgeRevision: .v3_1_1) == manual)
        #expect(manual.contains(AgentInstructions.legacyPromptCraft))
        #expect(manual.components(separatedBy: AgentInstructions.legacyPlannedVideoProjection).count == 2)
        #expect(AgentRuntimeHostContext.hostOwned(interfaceLanguage: language, tools: []).baseInstructions == manual)
    }

    @Test("refusal and route-test guidance reaches 3.8.2 projects only")
    func routeTestGuidance() {
        let manual = AgentInstructions.serverInstructions(language: language, knowledgeRevision: .v3_8_2)
        for text in [AgentInstructions.providerRefusals, AgentInstructions.routeTest] {
            #expect(manual.components(separatedBy: text).count == 2)
            #expect(!AgentInstructions.serverInstructions(language: language, knowledgeRevision: .v3_6_0).contains(text))
        }
        #expect(manual.contains("propose ONE cheap test"))
        #expect(manual.contains("never becomes a take, a frame or a reference"))
    }

    @Test("a 3.6.0 project gets the economy prompt craft instead of word counts")
    func economyManual() {
        let manual = AgentInstructions.serverInstructions(language: language, knowledgeRevision: .v3_6_0)
        #expect(!manual.contains("15–30 words"))
        #expect(!manual.contains("8–20 words"))
        #expect(!manual.contains("Silent video is usually a bug"))
        #expect(!manual.contains(AgentInstructions.legacyPlannedVideoProjection))
        #expect(manual.contains(AgentInstructions.economyPromptCraft))
        #expect(manual.contains(AgentInstructions.economyPlannedVideoProjection))
        #expect(manual.contains("compile_prompt steering entry"))
        #expect(manual.contains("Crew choices marked ASSUMED"))
        #expect(manual.contains("The score is built in post"))
        #expect(manual.contains(AgentInstructions.presentationContract))
        #expect(
            AgentRuntimeHostContext.hostOwned(interfaceLanguage: language, knowledgeRevision: .v3_6_0, tools: [])
                .baseInstructions == manual
        )
    }
}
