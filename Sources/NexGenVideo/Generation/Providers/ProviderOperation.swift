import Foundation
import MCP

/// A provider operation the agent may run directly, with the input schema it was checked against.
struct ProviderOperation: Sendable {
    indirect enum Input: Sendable, Equatable {
        case text
        case choice([String])
        case list(Input)
        case object([String: Input], required: Set<String>)

        /// The discovered schema offers nothing beyond the checked one and requires the same fields.
        func accepts(schema: Value) -> Bool {
            guard case .object(let schema) = schema, let type = schema["type"]?.stringValue else { return false }
            switch self {
            case .text:
                return type == "string"
            case .choice(let allowed):
                let offered = schema["const"].map { [$0] } ?? schema["enum"]?.arrayValue ?? []
                return type == "string" && !offered.isEmpty
                    && offered.allSatisfy { value in value.stringValue.map(allowed.contains) ?? false }
            case .list(let item):
                return type == "array" && schema["items"].map(item.accepts(schema:)) ?? false
            case .object(let fields, let required):
                guard type == "object", ["anyOf", "oneOf", "allOf"].allSatisfy({ schema[$0] == nil }) else { return false }
                let offered = schema["properties"]?.objectValue ?? [:]
                return Set((schema["required"]?.arrayValue ?? []).compactMap(\.stringValue)) == required
                    && required.isSubset(of: Set(offered.keys))
                    && offered.allSatisfy { name, value in fields[name]?.accepts(schema: value) ?? false }
            }
        }

        /// The call's value in the checked shape; objects and lists may arrive as JSON text.
        func value(_ raw: Any, path: String) throws -> Value {
            func refused(_ expected: String) -> ToolError { ToolError("\(path) must be \(expected).") }
            func decoded() -> Any {
                guard let text = raw as? String, let data = text.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) else { return raw }
                return json
            }
            switch self {
            case .text:
                guard let text = raw as? String else { throw refused("a string") }
                return .string(text)
            case .choice(let allowed):
                guard let text = raw as? String, allowed.contains(text) else {
                    throw refused("one of: " + allowed.joined(separator: ", "))
                }
                return .string(text)
            case .list(let item):
                guard let values = decoded() as? [Any] else { throw refused("a list") }
                return .array(try values.enumerated().map { try item.value($0.element, path: "\(path)[\($0.offset)]") })
            case .object(let fields, let required):
                guard let values = decoded() as? [String: Any] else { throw refused("an object") }
                let missing = required.subtracting(values.keys).sorted()
                guard missing.isEmpty else { throw ToolError("\(path) needs \(missing.joined(separator: ", ")).") }
                var result: [String: Value] = [:]
                for (name, value) in values {
                    guard let field = fields[name] else {
                        throw ToolError("\(path) takes only \(fields.keys.sorted().joined(separator: ", ")), not '\(name)'.")
                    }
                    result[name] = try field.value(value, path: "\(path).\(name)")
                }
                return .object(result)
            }
        }
    }

    let provider: GenerationProvider
    let name: String
    let input: Input

    static func runnable(_ tools: [MCPProviderClient.DiscoveredTool], provider: GenerationProvider) -> [ProviderOperation] {
        all.filter { operation in
            operation.provider == provider
                && tools.contains { $0.name == operation.name && operation.input.accepts(schema: $0.inputSchema) }
        }
    }

    static let names = Set(all.map(\.name)).sorted().joined(separator: ", ")

    func arguments(_ raw: Any?) throws -> [String: Value] {
        try input.value(raw ?? [String: Any](), path: "arguments").objectValue ?? [:]
    }

    /// Input schemas as Higgsfield's MCP server published them on 2026-12-25.
    static let all: [ProviderOperation] = [
        ProviderOperation(provider: .higgsfield, name: "remove_background", input: .object([
            "params": .object(["media_id": .text, "media_type": .choice(["image", "video"]), "run_id": .text],
                              required: ["media_id", "media_type"]),
        ], required: ["params"])),
        ProviderOperation(provider: .higgsfield, name: "media_upload", input: .object([
            "content_type": .text, "filename": .text,
            "files": .list(.object(["content_type": .text, "filename": .text], required: ["filename"])),
            "method": .choice(["upload_url"]), "source_type": .choice(["file_input"]),
            "surface": .choice(["mcp", "3d_justu"]), "workspace_id": .text,
        ], required: [])),
        ProviderOperation(provider: .higgsfield, name: "media_confirm", input: .object([
            "media_id": .text, "media_ids": .list(.text), "source_type": .choice(["file_input"]),
            "type": .choice(["image", "video", "audio", "file"]), "workspace_id": .text,
        ], required: ["type"])),
        ProviderOperation(provider: .higgsfield, name: "media_import_url", input: .object([
            "url": .text, "filename": .text, "type": .choice(["auto", "image", "video", "audio"]),
        ], required: ["url"])),
    ]
}
