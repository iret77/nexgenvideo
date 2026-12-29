import Foundation

// Drives one embedded `claude -p` session for ONE chat: starts the subprocess on the first message,
// streams its stdout through the decoder + mapper, writes follow-up user messages to stdin (the live
// process is the conversation's memory), and publishes the running conversation back to the agent panel
// via `onUpdate`. A new instance can `--resume` a prior session id and be seeded with its transcript, so
// the chat's memory + display survive a tab switch, cancel, or app reload.
//
// MainActor-isolated: all state + publishing happen on the main thread; the only suspension points are
// awaiting the line stream. Dependencies are injected so the error paths are unit-testable without a
// real `claude` binary.

@MainActor
final class ClaudeCodeRuntime {

    private let pluginDirectories: [URL]
    private let mcpPort: Int
    /// When set, the session is launched with `--resume <id>` so `claude` restores this chat's memory.
    private let resumeSessionId: String?
    private let resolveExecutable: () -> URL?
    private let resolveWorkingDirectory: @MainActor () -> URL?
    /// Reports `claude`'s confirmed session id (from `system/init`) once, so the app can persist it and
    /// `--resume` this chat after a tab switch, cancel, or app reload.
    private let onSessionId: (@MainActor (String) -> Void)?
    /// Fired when `claude` reports our `--resume` id as unknown (project moved to another Mac, session
    /// store cleared, session expired): the turn errors with no `system/init` and the error text echoes
    /// the exact id. The app clears the stored id so the chat isn't poisoned into resuming a dead id.
    /// Deliberately narrow — a transient failure (not logged in) neither errors on our id nor is matched.
    private let onResumeFailed: (@MainActor () -> Void)?
    private let onAuthenticationRequired: (@MainActor () -> Void)?
    private let onUpdate: @MainActor ([AgentMessage], _ isStreaming: Bool) -> Void
    private let systemInstructions: String
    private let cliVersion: String?
    private let model: String?
    private let onRuntimeEvents: (@MainActor ([ClaudeStreamEvent]) -> Void)?
    private let onRuntimeFailure: (@MainActor (AgentRuntimeFailure) -> Void)?
    /// The CLI quit on its own; this runtime only knows its first session ID, so the owner replaces it.
    private let onProcessEnded: (@MainActor () -> Void)?

    private var mapper = ClaudeCodeEventMapper()
    private var process: ClaudeCodeProcess?
    private var readTask: Task<Void, Never>?
    /// Bumped on every `stop()`; a `consume` loop only publishes while its captured value still matches,
    /// so a torn-down session can never repaint a fresh transcript with its stale messages.
    private var generation = 0
    private var reportedSessionId = false
    private var resumeFailureHandled = false
    private let appSessionId: UUID?
    private let runtimeGenerationID: UUID

    init(
        pluginDirectories: [URL] = [],
        mcpPort: Int = 19789,
        appSessionId: UUID? = nil,
        runtimeGenerationID: UUID = UUID(),
        resumeSessionId: String? = nil,
        seedMessages: [AgentMessage] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        resolveExecutable: (() -> URL?)? = nil,
        resolveWorkingDirectory: @MainActor @escaping () -> URL?,
        onSessionId: (@MainActor (String) -> Void)? = nil,
        onResumeFailed: (@MainActor () -> Void)? = nil,
        onAuthenticationRequired: (@MainActor () -> Void)? = nil,
        systemInstructions: String = AgentInstructions.serverInstructions,
        cliVersion: String? = nil,
        model: String? = nil,
        onRuntimeEvents: (@MainActor ([ClaudeStreamEvent]) -> Void)? = nil,
        onRuntimeFailure: (@MainActor (AgentRuntimeFailure) -> Void)? = nil,
        onProcessEnded: (@MainActor () -> Void)? = nil,
        onUpdate: @MainActor @escaping ([AgentMessage], Bool) -> Void
    ) {
        self.pluginDirectories = pluginDirectories
        self.mcpPort = mcpPort
        self.appSessionId = appSessionId
        self.runtimeGenerationID = runtimeGenerationID
        self.resumeSessionId = resumeSessionId
        self.resolveExecutable = resolveExecutable ?? { ClaudeCodeLocator.locateOnly(environment: environment) }
        self.resolveWorkingDirectory = resolveWorkingDirectory
        self.onSessionId = onSessionId
        self.onResumeFailed = onResumeFailed
        self.onAuthenticationRequired = onAuthenticationRequired
        self.systemInstructions = systemInstructions
        self.cliVersion = cliVersion
        self.model = model
        self.onRuntimeEvents = onRuntimeEvents
        self.onRuntimeFailure = onRuntimeFailure
        self.onProcessEnded = onProcessEnded
        self.onUpdate = onUpdate
        if !seedMessages.isEmpty { mapper.seed(seedMessages) }
    }

    var messages: [AgentMessage] { mapper.messages }

    func appendTranscriptOnly(_ message: AgentMessage) {
        mapper.appendTranscriptOnly(message)
    }

    func replaceToolResult(
        containingText text: String,
        with result: ToolResult
    ) {
        mapper.replaceToolResult(containingText: text, with: result)
    }

    /// `context` (e.g. the user's current selection) is prepended to the payload sent to the model but
    /// never shown in the transcript — the user sees exactly what they typed.
    @discardableResult
    func send(
        text: String,
        context: String? = nil,
        imageBlocks: [[String: Any]] = [],
        hidden: Bool = false,
        presentation: AgentUserPresentation? = nil
    ) -> Bool {
        mapper.appendUserText(text, hidden: hidden, presentation: presentation)
        let payload = context.map { "\($0)\n\n\(text)" } ?? text
        if process == nil {
            guard startSession(firstMessage: payload, imageBlocks: imageBlocks) else { return false }
        } else {
            guard process?.send(
                line: ClaudeCodeLaunch.userMessageLine(payload, imageBlocks: imageBlocks)
            ) == true else {
                generation &+= 1
                retireCurrentProcess()
                fail("Claude Code stopped before the next turn could start.")
                return false
            }
        }
        onUpdate(mapper.messages, true)
        return true
    }

    func stop() {
        generation &+= 1
        retireCurrentProcess()
        onUpdate(mapper.messages, false)
    }

    private func retireCurrentProcess() {
        let reader = readTask
        reader?.cancel()
        readTask = nil
        let child = process
        child?.terminate()
        process = nil
        let previous = stopDrain
        stopDrain = Task { @MainActor in
            let priorStopped = await previous?.value ?? true
            await child?.shutdownAndWait()
            await reader?.value
            return priorStopped && (child.map { !$0.isRunning && $0.exitStatus != nil } ?? true)
        }
    }

    func waitUntilStopped() async -> Bool {
        let drained = await stopDrain?.value ?? true
        return drained && process == nil
    }

    /// Returns true if the process started (and the first message was sent); false on failure
    /// (a note is appended and published before returning).
    private func startSession(firstMessage: String, imageBlocks: [[String: Any]] = []) -> Bool {
        guard let executable = resolveExecutable() else {
            fail("Claude Code CLI not found. Install it, then check Settings → Agent.")
            return false
        }
        guard let workingDirectory = resolveWorkingDirectory() else {
            fail("No project folder is selected for the Claude Code runtime.")
            return false
        }
        let config = ClaudeCodeLaunchConfig(
            workingDirectory: workingDirectory,
            pluginDirectories: pluginDirectories,
            pluginMcpServers: Self.loadPluginMcpServers(pluginDirectories)
                .merging(Self.externalMcpServers()) { existing, _ in existing },
            mcpPort: mcpPort,
            model: model,
            // #201: hand `claude -p` the FULL operating manual as a hard --append-system-prompt (it
            // already ends with the presentation contract), at parity with the API-key agent which gets
            // serverInstructions as its `system:` prompt. The MCP-advertised `instructions` field is a
            // soft protocol hint, not guaranteed injection — this closes that backend gap.
            appendSystemPrompt: systemInstructions,
            resumeSessionId: resumeSessionId,
            appSessionId: appSessionId,
            runtimeGenerationId: runtimeGenerationID,
            cliVersion: cliVersion
        )
        let newProcess = ClaudeCodeProcess()
        do {
            let stream = try newProcess.start(
                executableURL: executable,
                arguments: ClaudeCodeLaunch.arguments(config),
                workingDirectory: workingDirectory,
                environment: Self.childEnvironment()
            )
            process = newProcess
            guard newProcess.send(
                line: ClaudeCodeLaunch.userMessageLine(firstMessage, imageBlocks: imageBlocks)
            ) else {
                retireCurrentProcess()
                fail("Failed to send the first turn to Claude Code.")
                return false
            }
            let gen = generation   // captured NOW, not inside the task: a stop() before consume runs must invalidate it
            readTask = Task { [weak self] in
                await self?.consume(stream, generation: gen)
            }
            return true
        } catch {
            fail("Failed to start Claude Code: \(error.localizedDescription)")
            return false
        }
    }

    private func consume(_ stream: AsyncThrowingStream<String, Error>, generation gen: Int) async {
        var sawOutput = false
        var authenticationEvents = ClaudeCodeAuthenticationEventBuffer()
        do {
            for try await line in stream {
                if gen == generation, ClaudeStreamDecoder.isPartialMessage(line) {
                    onRuntimeEvents?([.lifeSign])
                    continue
                }
                let diagnosticID = HangDiagnosticRecorder.shared.record(.runtimeApply, values: [Double(line.utf8.count)])
                defer { HangDiagnosticRecorder.shared.record(.runtimeApply, correlation: diagnosticID, end: true) }
                guard gen == generation else { return }   // stopped / rotated before this line: don't ingest or publish
                let decoded = ClaudeStreamDecoder.decode(line: line)
                guard !decoded.isEmpty else { continue }
                if case .lifeSign? = decoded.first {
                    onRuntimeEvents?(decoded)
                    continue
                }
                sawOutput = true
                let events: [ClaudeStreamEvent]
                switch authenticationEvents.receive(decoded) {
                case .waiting:
                    continue
                case .authenticationRequired:
                    retireCurrentProcess()
                    onRuntimeFailure?(AgentRuntimeFailure(
                        kind: .authenticationRequired,
                        message: "Claude Code authentication is required."
                    ))
                    onAuthenticationRequired?()
                    onUpdate(mapper.messages, false)
                    return
                case .events(let ready):
                    events = ready
                }
                for event in events { mapper.ingest(event) }
                if !reportedSessionId, let sid = mapper.sessionId {
                    reportedSessionId = true
                    onSessionId?(sid)
                }
                // A dead --resume id: the turn errors WITHOUT a system/init, and claude echoes the exact
                // id it couldn't find. Narrow on purpose (not a generic "no output"): a transient auth
                // failure never emits our id, so its still-valid session is preserved.
                if let rid = resumeSessionId, !reportedSessionId, !resumeFailureHandled,
                   events.contains(where: { if case .turnFinished(true, let m?, _) = $0 { return m.contains(rid) } else { return false } }) {
                    resumeFailureHandled = true
                    mapper.appendNote("Couldn't resume the previous Claude session (it's no longer available) — your next message will start a fresh one.")
                    onResumeFailed?()
                }
                onRuntimeEvents?(events)
                let finished = events.contains { event in
                    if case .turnFinished = event { return true }
                    return false
                }
                onUpdate(mapper.messages, !finished)
            }
        } catch {
            let message = "Claude Code stream error: \(error.localizedDescription)"
            mapper.appendNote(message)
            onRuntimeFailure?(AgentRuntimeFailure(kind: .transport, message: message))
        }
        guard gen == generation else { return }
        let trailingEvents = authenticationEvents.flush()
        for event in trailingEvents { mapper.ingest(event) }
        onRuntimeEvents?(trailingEvents)
        // A session that ends with no parseable output almost always means claude exited early
        // (not logged in, a rejected flag/MCP config, a missing plugin venv, …). Surface its stderr
        // so the failure isn't silent.
        if !sawOutput, !Task.isCancelled {
            let stderr = (process?.drainStderr() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let message = stderr.isEmpty
                ? "Claude Code produced no output. Verify the CLI runs and is logged in — try `claude -p \"hi\"` in Terminal."
                : "Claude Code produced no output.\nstderr:\n\(stderr)"
            mapper.appendNote(message)
            onRuntimeFailure?(AgentRuntimeFailure(kind: .protocolViolation, message: message))
        }
        retireCurrentProcess()
        onUpdate(mapper.messages, false)
        onProcessEnded?()
    }

    private func fail(_ note: String) {
        mapper.appendNote(note)
        onRuntimeFailure?(AgentRuntimeFailure(kind: .backendUnavailable, message: note))
        onUpdate(mapper.messages, false)
    }

    // MARK: - Launch resolution (I/O)

    /// Read each external plugin dir's `.mcp.json` and return its servers (name → serialized JSON
    /// entry), expanding `${CLAUDE_PLUGIN_ROOT}` to the plugin dir. Lets an external Claude-Code
    /// plugin's MCP server coexist with `nexgen` under `--strict-mcp-config`. First-party format packs
    /// are native and contribute no plugin dir, so `dirs` is only the dev "extra plugin folder".
    private static func loadPluginMcpServers(_ dirs: [URL]) -> [String: String] {
        var result: [String: String] = [:]
        for dir in dirs {
            let url = dir.appendingPathComponent(".mcp.json")
            guard let data = try? Data(contentsOf: url),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let servers = json["mcpServers"] as? [String: Any]
            else { continue }
            for (name, entry) in servers {
                guard let entryData = try? JSONSerialization.data(withJSONObject: entry),
                      let entryString = String(data: entryData, encoding: .utf8)
                else { continue }
                result[name] = entryString.replacingOccurrences(of: "${CLAUDE_PLUGIN_ROOT}", with: dir.path)
            }
        }
        return result
    }

    static func externalMcpServers() -> [String: String] {
        ExternalMcpServers.runtimeEntries()
    }

    private static let providerEnvNames: [(GenerationProvider, String)] = [
        (.fal, "FAL_KEY"),
        (.runway, "RUNWAYML_API_SECRET"),
        (.elevenlabs, "ELEVENLABS_API_KEY"),
        (.marble, "WORLD_LABS_API_KEY"),
    ]

    /// Environment for the spawned `claude`: inherit the app's, augment PATH with the common
    /// tool locations a Finder-launched app misses (so the plugin's python/uv/claude resolve), and
    /// inject the BYO provider keys the pipeline's render step reads (e.g. FAL_KEY).
    static func childEnvironment(
        source: [String: String] = ProcessInfo.processInfo.environment,
        providerKey: (GenerationProvider) -> String? = { ProviderKeychain.load($0) }
    ) -> [String: String] {
        var env = source
        env["PATH"] = ClaudeCodeLocator.runtimePath(existing: env["PATH"], home: NSHomeDirectory())
        for (provider, name) in providerEnvNames {
            if let key = providerKey(provider) { env[name] = key }
        }
        // Projects live below the home folder, so claude reads ~/.claude/CLAUDE.md as project memory despite --setting-sources.
        env["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
        env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
        // Provider and pipeline operations may legitimately run for several minutes.
        env["MCP_TOOL_TIMEOUT"] = "1800000"
        env["MCP_TOOL_IDLE_TIMEOUT"] = "1800000"
        return env
    }

    private var stopDrain: Task<Bool, Never>?
}
