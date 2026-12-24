import Foundation
import os

/// A server-run tool step (tool search) kept byte-exact so later requests replay it unchanged.
struct AnthropicServerToolBlock: Codable, Sendable, Equatable {
    private let encodedJSON: Data

    init(json: [String: Any]) throws {
        switch json["type"] as? String {
        case "server_tool_use":
            guard let id = json["id"] as? String, !id.isEmpty,
                  let name = json["name"] as? String, !name.isEmpty,
                  json["input"] is [String: Any] else {
                throw AnthropicClientError.streamError("Server tool call is incomplete.")
            }
        case "tool_search_tool_result":
            guard let id = json["tool_use_id"] as? String, !id.isEmpty,
                  json["content"] is [String: Any] else {
                throw AnthropicClientError.streamError("Tool search result is incomplete.")
            }
        default:
            throw AnthropicClientError.streamError("Unexpected server tool block type.")
        }
        encodedJSON = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }

    var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: encodedJSON) as? [String: Any]) ?? [:]
    }

    var canonicalJSON: String { String(decoding: encodedJSON, as: UTF8.self) }

    /// Tools a search result surfaced; empty for any other block.
    var referencedToolNames: [String] {
        let object = json
        guard object["type"] as? String == "tool_search_tool_result",
              let content = object["content"] as? [String: Any],
              let references = content["tool_references"] as? [[String: Any]] else { return [] }
        return references.compactMap { $0["tool_name"] as? String }
    }

    init(from decoder: any Decoder) throws {
        let data = try decoder.singleValueContainer().decode(Data.self)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AnthropicClientError.streamError("Invalid saved server tool block.")
        }
        try self.init(json: json)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(encodedJSON)
    }
}

/// Server-side tool search with deferred loading for the API-key backend.
enum AnthropicToolSearch {
    static let toolType = "tool_search_tool_regex_20251119"
    static let toolName = "tool_search_tool_regex"

    private static let rejectedModels = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    /// On for every model from Claude 4.5 (the documented floor) and for ids without a readable
    /// version, because the Models API has no flag for it. Off once the provider rejected it.
    static func isSupported(modelID: String) -> Bool {
        guard !rejectedModels.withLock({ $0.contains(modelID) }) else { return false }
        guard let version = parsedVersion(fromID: modelID) else { return true }
        return !version.lexicographicallyPrecedes([4, 5])
    }

    /// Kept for this launch only, so a restart tries the model again.
    static func recordRejection(modelID: String) {
        rejectedModels.withLock { _ = $0.insert(modelID) }
    }

    /// Longer digit runs are snapshot dates, not versions.
    private static func parsedVersion(fromID id: String) -> [Int]? {
        let numbers = id.split(whereSeparator: { $0 == "-" || $0 == "." })
            .filter { $0.count <= 2 }
            .compactMap { Int($0) }
        guard let major = numbers.first else { return nil }
        return [major, numbers.dropFirst().first ?? 0]
    }

    /// Tools that stay loaded up front, or nil when every tool loads directly without search.
    static func loadedToolNames(_ names: [String], enabled: Bool, pinned: Set<String> = []) -> Set<String>? {
        guard enabled else { return nil }
        let all = Set(names)
        let core = all.intersection(ToolDefinitions.core.map(\.rawValue))
        let loaded = core.union(all.intersection(pinned))
        guard !core.isEmpty, loaded.count < all.count, !all.contains(toolName) else { return nil }
        return loaded
    }

    /// Non-core tools a chat called before any search result in it surfaced them.
    static func toolsUsedBeforeSurfacing(_ messages: [AgentMessage]) -> Set<String> {
        let core = Set(ToolDefinitions.core.map(\.rawValue))
        var surfaced: Set<String> = []
        var used: Set<String> = []
        for message in messages where message.role == .assistant && !message.isIncompleteAPIResponse {
            for block in message.blocks {
                switch block {
                case .serverTool(let server):
                    surfaced.formUnion(server.referencedToolNames)
                case .toolUse(_, let name, _) where !core.contains(name) && !surfaced.contains(name):
                    used.insert(name)
                default:
                    break
                }
            }
        }
        return used
    }

    static var searchToolBlock: [String: Any] {
        ["type": toolType, "name": toolName]
    }
}
