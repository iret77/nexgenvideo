import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Tool calls and field paths in the agent's instructions")
struct InstructionReferenceTests {
    private func texts() throws -> [(source: String, text: String)] {
        let contract = try CurrentMusicvideoFixture.load()
        return [(source: "manual", text: AgentInstructions.serverInstructions)]
            + (try contract.order.map { (source: $0, text: try contract.instructions(for: $0)) })
    }

    @Test("every written-out tool call is one the tool accepts")
    func toolCallsMatchTheirSchema() throws {
        var problems: [String] = []
        var checked = 0
        for (source, text) in try texts() {
            for match in text.matches(of: #/\b([a-z]+(?:_[a-z0-9]+)*)\(([^()]*)\)/#) {
                let name = String(match.output.1)
                guard let tool = ToolDefinitions.all.first(where: { $0.name.rawValue == name }) else {
                    if name.contains("_") { problems.append("\(source): no tool \(name)") }
                    continue
                }
                checked += 1
                let properties = tool.inputSchema["properties"] as? [String: Any] ?? [:]
                let arguments = match.output.2.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                for argument in arguments where argument != "..." && !argument.hasPrefix("\"") {
                    let field = String(argument.prefix { $0 != "=" && $0 != ":" })
                    if properties[field] == nil { problems.append("\(source): \(name) has no \(field)") }
                }
                let required = tool.inputSchema["required"] as? [String] ?? []
                if !arguments.contains("..."), arguments.filter({ $0 != "project_dir" }).count < required.count {
                    problems.append("\(source): \(match.output.0) lacks one of \(required)")
                }
            }
        }
        #expect(problems.isEmpty, "\(problems)")
        #expect(checked > 0)
    }

    @Test("every field path exists in a tool schema")
    func fieldPathsExist() throws {
        // Results the host returns or artifacts it stores; no tool takes them as input.
        let returned: Set<String> = [
            "get_project_state.execution_input_contract", "list_models.production_routes", "structure_resolution.status",
            "structure_resolution.user_text", "interpretation.section_labels", "analysis.sections[].index", "brief.visual_medium_notes",
        ]
        let fileTypes: Set<String> = ["md", "json", "yaml", "txt", "png"]
        var unknown: Set<String> = []
        for (source, text) in try texts() {
            for match in text.matches(of: #/[A-Za-z_]\w*(?:\[\])?(?:\.[A-Za-z_]\w*(?:\[\])?)+/#) {
                let path = String(match.output)
                let names = path.replacing("[]", with: "").split(separator: ".").map(String.init)
                guard !returned.contains(path), path != "e.g", names[0] != "core", !fileTypes.contains(names[names.count - 1]),
                      !ToolDefinitions.all.contains(where: { Self.contains(names, in: $0.inputSchema) }) else { continue }
                unknown.insert("\(source): \(path)")
            }
        }
        #expect(unknown.isEmpty, "\(unknown.sorted())")
    }

    @Test("both Frames roles are compiled from next_render_shot unchanged")
    func framesPromptComesFromTheHost() throws {
        let compile = try #require(ToolDefinitions.all.first { $0.name == .compilePrompt })
        let fields = try #require(compile.inputSchema["properties"] as? [String: [String: Any]])
        for text in [AgentInstructions.serverInstructions, compile.description, fields["intent"]?["description"] as? String ?? ""] {
            #expect(!text.contains("t=0"))
            #expect(text.contains("visual_prompt"))
        }
    }

    /// Whether `names` descend through nested properties, starting at any level.
    private static func contains(_ names: [String], in schema: [String: Any]) -> Bool {
        let children = properties(of: schema)
        return descends(names[...], from: schema) || children.values.contains { contains(names, in: $0) }
    }

    private static func descends(_ names: ArraySlice<String>, from schema: [String: Any]) -> Bool {
        guard let name = names.first else { return true }
        guard let child = properties(of: schema)[name] else { return false }
        return descends(names.dropFirst(), from: child)
    }

    private static func properties(of schema: [String: Any]) -> [String: [String: Any]] {
        if let items = schema["items"] as? [String: Any] { return properties(of: items) }
        return (schema["properties"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
    }
}
