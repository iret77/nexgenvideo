import Foundation
import Testing

@testable import NexGenVideo

@MainActor
@Suite("Production upgrade blocker")
struct ProductionUpgradeBlockerTests {

    @Test("an unsent draft with a staged task does not block a pack upgrade")
    func unsentDraftDoesNotBlock() {
        let editor = EditorViewModel()
        let service = editor.agentService
        #expect(service.stageTask(AgentService.PendingFunction(
            title: "Apply a project change", systemImage: "pencil",
            prompt: "Apply the requested change.", requiresDirection: true)))
        service.draft = "Darken the opposite wall"
        #expect(service.pendingFunction != nil)
        #expect(AppState.productionUpgradeAgentBlocker(editor) == nil)
    }

    @Test("a pending dialog is named as the blocker")
    func pendingDialogIsNamed() throws {
        let editor = EditorViewModel()
        try editor.agentService.presentDialog(AgentDialog(
            id: "t", title: "Track", symbol: "waveform", intro: nil, costHint: nil,
            confirmLabel: "Attach", textField: nil, sections: []))
        #expect(editor.agentService.composerBlocker == .dialog)
        #expect(AppState.productionUpgradeAgentBlocker(editor)?.message == "Answer the agent's question first")
    }

    @Test("a running agent turn is named as the blocker")
    func streamingIsNamed() {
        let editor = EditorViewModel()
        editor.agentService.isStreaming = true
        #expect(AppState.productionUpgradeAgentBlocker(editor)?.message == "Wait for the agent to finish")
    }
}
