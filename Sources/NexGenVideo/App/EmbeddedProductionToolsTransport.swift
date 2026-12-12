import Foundation

@MainActor
final class EmbeddedProductionToolsTransport {
    struct Operation {
        let name: String
        let arguments: [String: Any]
        var expectError = false
    }

    var operations: [Operation] = []
    private(set) var sessions: [[String: Any]] = []
    private(set) var exchanges: [[String: Any]] = []
    private(set) var lines: [String] = []
    private(set) var failure: String?
    private(set) var completedTurns = 0
    private let output: URL
    private let http = URLSession(configuration: .ephemeral)
    private var drivers: [Driver] = []

    init(output: URL) { self.output = output }

    func adapter() -> ClaudeCodeRuntimeAdapter {
        ClaudeCodeRuntimeAdapter { [self] request, callbacks in
            let driver = Driver(owner: self, request: request, callbacks: callbacks)
            drivers.append(driver)
            return driver
        }
    }

    func close() async {
        drivers.forEach { $0.stop() }
        for driver in drivers { _ = await driver.waitUntilStopped() }
        http.invalidateAndCancel()
    }

    private func persist() throws {
        try Self.write(sessions, to: output.appendingPathComponent("sessions.json"))
        try Self.write(exchanges, to: output.appendingPathComponent("mcp-exchanges.json"))
        try Self.write(lines, to: output.appendingPathComponent("model-lines.json"))
    }

    nonisolated static func write(_ value: Any, to path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(to: path)
    }

    private func rpc(_ method: String, parameters: [String: Any], request: AgentRuntimeSessionRequest,
                     runtimeID: UUID? = nil) async throws -> [String: Any] {
        guard WorkspaceUIAcceptance.isRequested, request.mcpPort == Int(MCPService.port),
              let endpoint = URL(string: "http://127.0.0.1:\(request.mcpPort)/mcp") else {
            throw ToolError("The embedded acceptance must use the existing native MCP endpoint.")
        }
        let id = exchanges.count + 1
        let body: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": parameters]
        var call = URLRequest(url: endpoint)
        call.timeoutInterval = 120
        call.httpMethod = "POST"
        call.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.setValue("application/json", forHTTPHeaderField: "Accept")
        call.setValue("http://127.0.0.1:\(request.mcpPort)", forHTTPHeaderField: "Origin")
        if method != "initialize" { call.setValue("2025-03-26", forHTTPHeaderField: "MCP-Protocol-Version") }
        call.setValue(request.sessionID.uuidString, forHTTPHeaderField: MCPHTTPServer.agentSessionHeader)
        call.setValue((runtimeID ?? request.runtimeGenerationID).uuidString, forHTTPHeaderField: MCPHTTPServer.agentRuntimeHeader)
        let (bytes, response) = try await http.data(for: call)
        guard let response = response as? HTTPURLResponse,
              let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              (object["id"] as? Int == id || (runtimeID != nil && response.statusCode == 409 && object["error"] != nil)) else { throw ToolError("The actual MCP response lost its request identity.") }
        exchanges.append(["request": body, "response": object, "status": response.statusCode,
            "sessionID": request.sessionID.uuidString, "runtimeID": (runtimeID ?? request.runtimeGenerationID).uuidString])
        try persist()
        guard response.statusCode == 200 || (runtimeID != nil && response.statusCode == 409) else { throw ToolError("The native MCP request failed with HTTP \(response.statusCode).") }
        return object
    }

    private func run(request: AgentRuntimeSessionRequest, callbacks: ClaudeCodeRuntimeAdapter.Callbacks,
                     operations: [Operation]) async throws {
        guard WorkspaceUIAcceptance.isRequested, !operations.isEmpty else { throw ToolError("No explicit embedded acceptance operation.") }
        let config = ClaudeCodeLaunch.mcpConfigJSON(port: request.mcpPort, appSessionId: request.sessionID,
            runtimeGenerationId: request.runtimeGenerationID)
        let context = request.hostContext.toolSchemas.map { ["name": $0.name, "inputSchema": $0.inputSchema] as [String: Any] }
        sessions.append(["sessionID": request.sessionID.uuidString, "runtimeID": request.runtimeGenerationID.uuidString,
            "tools": context, "mcpConfig": try JSONSerialization.jsonObject(with: Data(config.utf8))])
        _ = try await rpc("initialize", parameters: ["protocolVersion": "2025-03-26", "capabilities": [:],
            "clientInfo": ["name": "ngv-controlled-embedded-acceptance", "version": "1"]], request: request)
        let inventory = try await rpc("tools/list", parameters: [:], request: request)
        guard let published = inventory["result"] as? [String: Any], let tools = published["tools"] as? [[String: Any]] else {
            throw ToolError("The real MCP service did not publish its tool inventory.")
        }
        let names = Set(tools.compactMap { $0["name"] as? String })
        let required = Set(["write_shotlist", "prepare_production_assets", "get_render_review_inputs",
            "write_script", "write_shot_planning_draft", "write_storyboard_bundle"])
        guard required.isSubset(of: names), !names.contains("write_render_review"),
              required.isSubset(of: Set(request.hostContext.toolSchemas.map(\.name))) else {
            throw ToolError("The actual embedded session lost a supported production tool or exposed the direct review writer.")
        }
        for operation in operations {
            try Task.checkCancellation()
            let id = UUID().uuidString, message = UUID().uuidString
            let input = String(decoding: try JSONSerialization.data(withJSONObject: operation.arguments, options: [.sortedKeys]), as: UTF8.self)
            let line = try AgentReviewChildOwnerTransport.toolUseLine(tool: operation.name, input: input, id: id, message: message)
            lines.append(line)
            callbacks.events(ClaudeStreamDecoder.decode(line: line))
            let params: [String: Any] = ["name": operation.name, "arguments": operation.arguments,
                "_meta": ["claudecode/toolUseId": id]]
            if operation.name == "get_render_review_inputs" {
                let refused = try await rpc("tools/call", parameters: params, request: request, runtimeID: UUID())
                guard refused["error"] != nil else { throw ToolError("MCP accepted a changed embedded runtime identity.") }
            }
            let envelope = try await rpc("tools/call", parameters: params, request: request)
            guard envelope["error"] == nil, let result = envelope["result"] as? [String: Any],
                  (result["isError"] as? Bool ?? false) == operation.expectError else {
                throw ToolError("Unexpected actual MCP outcome for " + operation.name)
            }
            let resultLine = String(decoding: try JSONSerialization.data(withJSONObject: ["type": "user",
                "message": ["content": [["type": "tool_result", "tool_use_id": id,
                    "content": result["content"] ?? [], "is_error": operation.expectError]]]], options: [.sortedKeys]), as: UTF8.self)
            lines.append(resultLine)
            callbacks.events(ClaudeStreamDecoder.decode(line: resultLine))
        }
        try persist()
        completedTurns += 1
        callbacks.events(ClaudeStreamDecoder.decode(line: "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false}"))
    }

    @MainActor private final class Driver: ClaudeCodeRuntimeDriving {
        private weak var owner: EmbeddedProductionToolsTransport?
        private let request: AgentRuntimeSessionRequest
        private let callbacks: ClaudeCodeRuntimeAdapter.Callbacks
        private var task: Task<Void, Never>?
        init(owner: EmbeddedProductionToolsTransport, request: AgentRuntimeSessionRequest, callbacks: ClaudeCodeRuntimeAdapter.Callbacks) {
            self.owner = owner; self.request = request; self.callbacks = callbacks
        }
        func send(text: String, context: String?, imageBlocks: [[String: Any]], hidden: Bool, presentation: AgentUserPresentation?) -> Bool {
            guard let owner, WorkspaceUIAcceptance.isRequested else { return false }
            let operations = owner.operations
            task = Task { @MainActor [request, callbacks, weak owner] in
                do { try await owner?.run(request: request, callbacks: callbacks, operations: operations) }
                catch {
                    owner?.failure = error.localizedDescription
                    callbacks.failure(.init(kind: .protocolViolation, message: error.localizedDescription))
                }
            }
            return true
        }
        func stop() { task?.cancel() }
        func waitUntilStopped() async -> Bool { await task?.value; return true }
    }
}
