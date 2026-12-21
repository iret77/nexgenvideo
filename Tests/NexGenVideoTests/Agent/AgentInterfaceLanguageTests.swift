import Foundation
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Agent interface language")
struct AgentInterfaceLanguageTests {
    @Test("The agent speaks the one language the shipped bundle declares")
    func shippedInterfaceLanguage() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/NexGenVideo/Resources/Info.plist")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: nil)
        let info = try #require(plist as? [String: Any])
        #expect(info["CFBundleLocalizations"] as? [String] == [AgentInterfaceLanguage.current.identifier])
        #expect(info["CFBundleDevelopmentRegion"] as? String == AgentInterfaceLanguage.current.identifier)
        #expect(AgentInterfaceLanguage.current.displayName == "English")
    }

    @Test("No instruction or tool lets an earlier chat language decide the output language")
    func onlyTheInterfaceLanguageIsNamed() {
        let manual = AgentRuntimeHostContext.hostOwned().systemInstructions
        #expect(manual.contains("The NexGenVideo interface language is English (en)."))
        #expect(!manual.localizedCaseInsensitiveContains("conversation language"))
        for tool in ToolDefinitions.all {
            #expect(!tool.description.localizedCaseInsensitiveContains("conversation language"), "\(tool.name.rawValue)")
        }
    }

    @Test("The embedded agent never reads the user's personal instruction files")
    func personalInstructionsStayOut() {
        let environment = ClaudeCodeRuntime.childEnvironment(source: ["PATH": "/usr/bin", "HOME": "/Users/someone"],
            providerKey: { _ in nil })
        #expect(environment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] == "1")
        #expect(environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] == "1")
        #expect(environment["HOME"] == "/Users/someone")
    }
}
