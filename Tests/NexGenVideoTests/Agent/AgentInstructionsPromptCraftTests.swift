import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Agent instructions for prompt craft")
struct AgentInstructionsPromptCraftTests {
    private let language = AgentInterfaceLanguage(identifier: "en", displayName: "English")

    @Test("the manual states the economy prompt craft, without word counts, also without a project")
    func economyManual() {
        let manual = AgentInstructions.serverInstructions(language: language)
        #expect(!manual.contains("15–30 words"))
        #expect(!manual.contains("8–20 words"))
        #expect(!manual.contains("Silent video is usually a bug"))
        #expect(manual.contains(AgentInstructions.promptCraft))
        #expect(manual.contains("only through the steering its Render Review was compiled with"))
        #expect(manual.contains("steering of get_render_review_inputs"))
        #expect(manual.contains("Crew choices marked ASSUMED"))
        #expect(manual.contains("The score is built in post"))
        #expect(manual.contains(AgentInstructions.presentationContract))
        #expect(AgentRuntimeHostContext.hostOwned(interfaceLanguage: language, tools: []).baseInstructions == manual)
    }
}
