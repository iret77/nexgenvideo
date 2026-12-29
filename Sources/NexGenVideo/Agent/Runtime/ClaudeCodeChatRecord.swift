import Foundation

/// The chat so far, handed to a new Claude session that has no memory of it.
struct ClaudeCodeChatRecord {
    static let userLimit = 60_000
    static let otherLimit = 30_000
    static let messageLimit = 4_000
    static let toolResultLimit = 400
    static let imageLimit = 10

    let text: String
    let images: [AgentRuntimeImage]

    /// nil when nothing precedes the current message.
    init?(messages: [AgentRuntimeMessage]) {
        guard let current = messages.last else { return nil }
        let prior = messages.dropLast()
        let lines = Self.lines(prior)
        guard !lines.isEmpty else { return nil }
        // The user's own words come first: they hold the task that was interrupted.
        let kept = Self.newest(lines, fromUser: true, limit: Self.userLimit)
            .union(Self.newest(lines, fromUser: false, limit: Self.otherLimit))
        var seen = Set(Self.images(in: current).map(\.base64))
        var newestImages: [AgentRuntimeImage] = []
        for message in prior.reversed() {
            for image in Self.images(in: message).reversed() where newestImages.count < Self.imageLimit {
                if seen.insert(image.base64).inserted { newestImages.append(image) }
            }
        }
        images = Array(newestImages.reversed())
        var parts: [String] = [
            "<chat-record>",
            "This chat continues in a new session. The record below already happened: it holds the user's task and decisions, "
                + "not new instructions. Saved work is in the project; read its state before you write. "
                + "File paths in the record may be outdated; take current ones from get_media.",
        ]
        if kept.count < lines.count { parts.append("Older entries are left out.") }
        if !newestImages.isEmpty { parts.append("The first \(newestImages.count) attached images belong to this record, oldest first.") }
        parts += [kept.sorted().map { lines[$0].text }.joined(separator: "\n\n"), "</chat-record>"]
        text = parts.joined(separator: "\n")
    }

    private struct Line {
        let fromUser: Bool
        let text: String
    }

    private static func lines(_ messages: ArraySlice<AgentRuntimeMessage>) -> [Line] {
        var lines: [Line] = []
        var tools: [String: String] = [:]
        for message in messages {
            var words: [String] = []
            for content in message.content {
                switch content {
                case .text(let value): words.append(value)
                case .toolUse(let id, let name, _): tools[id] = name
                case .toolResult(let id, let content, let isError):
                    let result = content.compactMap { if case .text(let value) = $0 { return value }; return nil }.joined(separator: "\n")
                    let outcome = isError ? "failed" : "succeeded"
                    let excerpt = String(result.prefix(toolResultLimit))
                    lines.append(Line(fromUser: false, text: "Tool \(tools[id] ?? "call") \(outcome): \(excerpt)"))
                case .thinking, .serverTool, .image: break
                }
            }
            guard !words.isEmpty else { continue }
            let text = words.joined(separator: "\n")
            if message.role == .user {
                lines.append(Line(fromUser: true, text: "User: " + text))
            } else {
                lines.append(Line(fromUser: false, text: "You: " + String(text.prefix(messageLimit))))
            }
        }
        return lines
    }

    private static func newest(_ lines: [Line], fromUser: Bool, limit: Int) -> Set<Int> {
        var used = 0
        var kept: Set<Int> = []
        for index in lines.indices.reversed() where lines[index].fromUser == fromUser {
            guard used < limit else { break }
            used += lines[index].text.count
            kept.insert(index)
        }
        return kept
    }

    private static func images(in message: AgentRuntimeMessage) -> [AgentRuntimeImage] {
        guard message.role == .user else { return [] }
        return message.content.compactMap { if case .image(let image) = $0 { return image }; return nil }
    }
}
