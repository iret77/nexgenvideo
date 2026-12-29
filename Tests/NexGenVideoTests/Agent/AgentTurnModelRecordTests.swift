import Foundation
import Testing
@testable import NexGenVideo

@Suite("Model of each turn")
struct AgentTurnModelRecordTests {
    private func turn(_ text: String) -> [AgentMessage] {
        [AgentMessage(role: .user, blocks: [.text(text)]), AgentMessage(role: .assistant, blocks: [.text("Answer")])]
    }

    private func record(_ message: AgentMessage, _ models: [String], connection: String = "claude-code") -> AgentTurnModelRecord {
        AgentTurnModelRecord(inputMessageID: message.id, connection: connection, clientVersion: "2.1.358", modelIDs: models, seconds: 60)
    }

    @Test("Each model shows its share of the session, and older turns stay unrecorded")
    func modelsWithTheirTurns() {
        let turns = [turn("1"), turn("2"), turn("3"), turn("4")]
        let models = AgentSessionModels(messages: turns.flatMap { $0 }, records: [
            record(turns[1][0], ["claude-opus-5-6"]), record(turns[2][0], ["claude-opus-5-6"]), record(turns[3][0], ["claude-sonnet-5-6"]),
        ])
        #expect(models.entries.map(\.title) == ["Not recorded · Turn 1", "Claude Opus 5.6 · Turns 2–3", "Claude Sonnet 5.6 · Turn 4"])
        #expect(models.entries[1].facts.first { $0.label == "Work time" }?.value == AgentActivityTiming.clock(120))
        #expect(models.log.contains("claude-opus-5-6"))
        #expect(models.log.contains("2.1.358"))
    }

    @Test("A tool result does not start a turn")
    func toolResultsStayInTheirTurn() {
        let input = AgentMessage(role: .user, blocks: [.text("Go")])
        let messages = [input, AgentMessage(role: .assistant, blocks: [.toolUse(id: "a", name: "get_timeline", inputJSON: "{}")]),
            AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "a", content: [.text("ok")], isError: false)]),
            AgentMessage(role: .assistant, blocks: [.text("Done")])]
        #expect(AgentSessionModels(messages: messages, records: [record(input, ["claude-opus-5-6"])]).entries.map(\.lastTurn) == [1])
    }

    @Test("A connection that reports no model says so instead of naming the setting")
    func unreportedModel() {
        let messages = turn("1")
        var silent = record(messages[0], [], connection: "codex-app-server")
        silent.requestedModel = "gpt"
        let entry = AgentSessionModels(messages: messages, records: [silent]).entries.first
        #expect(entry?.modelName == "Model not reported by this connection")
        #expect(entry?.facts.contains { $0.label == "Model ID" } == false)
    }

    @Test("Only known ID forms yield a name")
    func names() {
        #expect(AgentSessionModels.name("claude-haiku-4-5-20251001") == "Claude Haiku 4.5")
        #expect(AgentSessionModels.name("claude-fable-5") == "Claude Fable 5")
        #expect(AgentSessionModels.name("codex-test-model") == nil)
    }

    @Test("Records survive saving, and a session from before them still opens")
    func persistence() throws {
        var session = ChatSession(title: "Models", messages: turn("1"))
        let old = try #require(ChatSessionStore.encodeSession(session))
        #expect(!String(decoding: old, as: UTF8.self).contains("modelRecords"))
        session.modelRecords = [record(session.messages[0], ["claude-opus-5-6"])]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let chat = root.appendingPathComponent(ChatSessionStore.dirName)
        try FileManager.default.createDirectory(at: chat, withIntermediateDirectories: true)
        let file = chat.appendingPathComponent(session.id.uuidString + ".json")
        try old.write(to: file)
        #expect(try ChatSessionStore.loadThrowing(from: root).first?.modelRecords == nil)
        try #require(ChatSessionStore.encodeSession(session)).write(to: file)
        #expect(try ChatSessionStore.loadThrowing(from: root).first?.modelRecords == session.modelRecords)
    }
}
