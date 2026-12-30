import Foundation
import Testing
@testable import NexGenVideo

@Suite("Agent decision history")
@MainActor
struct AgentDecisionHistoryTests {
    @Test func persistedDecisionsRemainReadableWithoutIncludingRawCommands() throws {
        let receipt = AgentWorkflowRecord(title: "Lyrics", symbol: "doc.text", phase: "init",
            detail: "No lyrics supplied", attachmentNames: [], outcome: .skipped)
        let decision = AgentMessage(role: .user, blocks: [.text("internal workflow command")], hidden: true,
            userPresentation: .init(choiceRecord: nil, typedText: nil, workflowRecord: receipt))
        let plain = AgentMessage(role: .assistant, blocks: [.text("Working")])
        let restored = try JSONDecoder().decode([AgentMessage].self,
            from: JSONEncoder().encode([plain, decision]))
        let records = AgentDecisionHistoryView.records(in: restored)
        #expect(records.map(\.id) == [decision.id])
        #expect(records.first?.userPresentation?.workflowRecord?.outcome == .skipped)
        #expect(records.first?.userPresentation?.workflowRecord?.title == "Lyrics")
        #expect(records.first?.userPresentation?.typedText == nil)
    }

    @Test func stagedRevisionKeepsTheExactAssetWhenAnotherSameNamedAssetIsSelected() throws {
        let service = AgentService(refreshBackendStatusOnInit: false)
        let editor = EditorViewModel(agentService: service)
        service.loadSessions(from: nil)
        let first = MediaAsset(id: "first-source", url: URL(fileURLWithPath: "/tmp/first.mov"),
            type: .video, name: "Interview", duration: 10)
        let second = MediaAsset(id: "second-source", url: URL(fileURLWithPath: "/tmp/second.mov"),
            type: .video, name: "Interview", duration: 10)
        editor.mediaAssets = [first, second]
        editor.selectMediaAsset(first)
        let task = try #require(editor.selectedObjectRevisionTask)
        #expect(service.stageTask(task))
        editor.selectMediaAsset(second)
        #expect(task.prompt.contains("media asset ID first-source"))
        #expect(service.pendingFunction?.prompt == task.prompt)
        #expect(service.pendingFunction?.prompt.contains("second-source") == false)
        #expect(editor.selectedObjectRevisionTask?.prompt.contains("media asset ID second-source") == true)
        #expect(task.requiresDirection)
        #expect(service.messages.isEmpty)
    }

    @Test func multiClipRevisionNamesEveryTargetInsteadOfOnlyTheirCount() throws {
        let editor = EditorViewModel(agentService: AgentService(refreshBackendStatusOnInit: false))
        editor.setWorkspaceFocus(.edit)
        editor.timeline = Timeline(tracks: [Track(id: "video", type: .video, clips: [
            Clip(id: "clip-a", mediaRef: "source-a", startFrame: 0, durationFrames: 90),
            Clip(id: "clip-b", mediaRef: "source-b", startFrame: 90, durationFrames: 90),
        ])])
        editor.selectPreviewTab(id: PreviewTab.timeline.id)
        editor.selectedClipIds = ["clip-b", "clip-a"]
        let task = try #require(editor.selectedObjectRevisionTask)
        #expect(task.prompt.contains("timeline clip IDs clip-a, clip-b"))
        editor.selectedClipIds = ["clip-c", "clip-d"]
        #expect(task.prompt.contains("clip-c") == false)
        #expect(task.prompt.contains("clip-d") == false)
        editor.selectedClipIds = []
        editor.inspectedObject = nil
        #expect(editor.selectedObjectRevisionTask == nil)
    }

    @Test func requiredDirectionRejectsWhitespaceWithoutConsumingDraft() {
        let harness = ToolHarness()
        let service = harness.editor.agentService
        let task = AgentService.PendingFunction(title: "Revise section", systemImage: "pencil",
            prompt: "Revise the selected section.", requiresDirection: true)
        service.pendingFunction = task
        service.draft = "  \n "
        let messageIDs = service.messages.map(\.id)

        #expect(!service.sendWorkOrder(task, direction: service.draft, mentions: []))
        #expect(service.pendingFunction?.prompt == task.prompt)
        #expect(service.draft == "  \n ")
        #expect(service.messages.map(\.id) == messageIDs)
    }


    @Test func stagingDoesNotRunOrConsumeInstructionsAndBusyActionsPreserveTheCurrentTask() {
        let service = AgentService(refreshBackendStatusOnInit: false)
        service.loadSessions(from: nil)
        service.draft = "Keep the ending quiet"
        let task = AgentTask(title: "Revise music", systemImage: "music.note", prompt: "Revise timeline music.")
        #expect(service.stageTask(task))
        #expect(service.pendingFunction?.prompt == task.prompt)
        #expect(service.draft == "Keep the ending quiet")
        #expect(service.messages.isEmpty)
        #expect(!service.isStreaming)

        service.isStreaming = true
        defer { service.isStreaming = false }
        let next = AgentTask(title: "Revise captions", systemImage: "captions.bubble", prompt: "Revise captions.")
        #expect(!service.stageTask(next))
        #expect(!service.sendWorkOrder(next, direction: "Shorten them", mentions: []))
        #expect(!service.send(controlTurn: .init(command: "Apply the revision")))
        #expect(service.pendingFunction?.prompt == task.prompt)
        #expect(service.draft == "Keep the ending quiet")
        #expect(service.messages.isEmpty)
    }

    @Test func stagedTaskPersistsItsOriginAcrossWorkspaceAndSelectionChanges() throws {
        let service = AgentService(refreshBackendStatusOnInit: false)
        let editor = EditorViewModel(agentService: service)
        service.loadSessions(from: nil)
        editor.setWorkspaceFocus(.edit)
        editor.timeline = Timeline(tracks: [Track(id: "video", type: .video, clips: [
            Clip(id: "original-clip", mediaRef: "source", startFrame: 0, durationFrames: 90),
        ])])
        editor.selectPreviewTab(id: PreviewTab.timeline.id)
        editor.currentFrame = 42
        editor.inspectedObject = .clip("original-clip")
        let task = AgentTask(title: "Revise", systemImage: "pencil", prompt: "Revise this clip.")
        #expect(service.stageTask(task))
        let staged = try #require(service.pendingFunction)
        editor.inspectedObject = .clip("different-clip")
        editor.currentFrame = 7
        #expect(staged.originContext?.contains("original-clip") == true)
        let hint = try #require(staged.originContext)
        let start = try #require(hint.firstIndex(of: "{"))
        let end = try #require(hint.lastIndex(of: "}"))
        let origin = try JSONDecoder().decode(AgentTaskSelectionContext.self, from: Data(hint[start...end].utf8))
        #expect(origin.timelineFrame == 42)
        #expect(origin.workspace == "edit")
        #expect(origin.clips.map(\.clipID) == ["original-clip"])
        #expect(staged.originContext?.contains("different-clip") == false)
        let restored = try JSONDecoder().decode(AgentTask.self, from: JSONEncoder().encode(staged))
        #expect(restored == staged)
        #expect(service.stageTask(restored))
        #expect(service.pendingFunction?.originContext == staged.originContext)
    }

    @Test func replyRemainsBoundToItsConversationAndRequiresAnAnswer() throws {
        let service = AgentService(refreshBackendStatusOnInit: false)
        service.loadSessions(from: nil)
        let question = AgentMessage(role: .assistant, blocks: [.text("Which ending should I use?")])
        service.messages.append(question)
        #expect(service.stageReply(to: question.id))
        let reply = try #require(service.pendingFunction)
        #expect(reply.replyToMessageID == question.id)
        #expect(reply.requiresDirection)
        #expect(!service.sendWorkOrder(reply, direction: "  ", mentions: []))
        #expect(service.messages.count == 1)
        service.messages = []
        #expect(!service.stageReply(to: question.id))
        #expect(!service.sendWorkOrder(reply, direction: "The quiet ending", mentions: []))
        #expect(service.messages.isEmpty)
    }

    @Test("every kind of open decision keeps the typed reply and its target, and sends nothing", arguments: [
        AgentDialog.Purpose.chatClarification, .generationIntent, .workflowIntake, .mediaOrganization, .captionRevision, .modelChoice, .storyDecision,
    ])
    func anOpenDecisionKeepsTheReply(purpose: AgentDialog.Purpose) throws {
        let service = AgentService(refreshBackendStatusOnInit: false)
        service.loadSessions(from: nil)
        let question = AgentMessage(role: .assistant, blocks: [.text("Which ending should I use?")])
        service.messages.append(question)
        #expect(service.stageReply(to: question.id))
        service.draft = "The quiet ending"
        let reply = try #require(service.pendingFunction)
        try service.presentDialog(AgentDialog(id: "open", title: "Open decision", symbol: "questionmark", intro: nil, costHint: nil,
            confirmLabel: "Continue", textField: nil, sections: [], purpose: purpose))
        #expect(!service.sendWorkOrder(reply, direction: service.draft, mentions: []))
        #expect(service.messages.count == 1)
        #expect(AgentActivityComposer.resolve(dockOwner: AgentSurfaceState.resolve(.init(hasDialog: true)).dockOwner) == .input)
        #expect(AgentActivityComposer.sendBlocker(hasText: true, decision: service.composerBlocker, isStreaming: false, canStream: true)
            == "Resolve the open decision before sending this reply.")
        service.draft += " with the lamp"
        service.abandonDialog()
        #expect(service.pendingDialog == nil)
        #expect(service.draft == "The quiet ending with the lamp" && service.pendingFunction?.replyToMessageID == question.id)
    }

    @Test("the activity input answers the newest finished result, else sends a plain message")
    func composerAnswersNewestResult() throws {
        let service = AgentService(refreshBackendStatusOnInit: false)
        service.loadSessions(from: nil)
        #expect(service.composerTask.replyToMessageID == nil)
        #expect(service.composerTask.requiresDirection)
        let first = AgentMessage(role: .assistant, blocks: [.text("Which ending should I use?")])
        let request = AgentMessage(role: .user, blocks: [.text("Use the quiet one.")])
        let second = AgentMessage(role: .assistant, blocks: [.text("The quiet ending is set.")])
        service.messages = [first, request, second]
        #expect(service.composerTask.replyToMessageID == second.id)
        #expect(service.composerTask.requiresDirection)
        #expect(service.stageTask(.init(title: "Generate B-roll", systemImage: "film", prompt: "B-roll")))
        #expect(service.composerTask.title == "Generate B-roll")
    }

    @Test func oldTasksDecodeWithoutOriginOrReplyMetadata() throws {
        let data = Data(#"{"title":"Revise","systemImage":"pencil","prompt":"Revise this","requiresDirection":true}"#.utf8)
        let task = try JSONDecoder().decode(AgentTask.self, from: data)
        #expect(task.originContext == nil)
        #expect(task.replyToMessageID == nil)
        #expect(task.requiresDirection)
    }

}
