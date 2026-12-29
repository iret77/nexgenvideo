import Foundation
import Testing
@testable import NexGenVideo

@Suite("ClaudeCodeLaunch")
struct ClaudeCodeLaunchTests {

    private func valueAfter(_ flag: String, _ args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    @Test func mcpConfigJSONShape() {
        #expect(ClaudeCodeLaunch.mcpConfigJSON(port: 19789) ==
            #"{"mcpServers":{"nexgen":{"type":"http","url":"http://127.0.0.1:19789/mcp"}}}"#)
    }

    @Test func embeddedSessionIdentityIsCarriedInTheMCPHeader() {
        let sessionID = UUID(uuidString: "7D713075-EF8D-4428-BD9B-33888359267C")!
        let runtimeID = UUID(uuidString: "C73A3F70-A49C-4F05-BD9F-EA1223673554")!
        let json = ClaudeCodeLaunch.mcpConfigJSON(
            port: 19789,
            appSessionId: sessionID,
            runtimeGenerationId: runtimeID
        )
        let object = try? JSONSerialization.jsonObject(
            with: Data(json.utf8)
        ) as? [String: Any]
        let servers = object?["mcpServers"] as? [String: Any]
        let nexgen = servers?["nexgen"] as? [String: Any]
        let headers = nexgen?["headers"] as? [String: String]

        #expect(headers?[MCPHTTPServer.agentSessionHeader] == sessionID.uuidString)
        #expect(headers?[MCPHTTPServer.agentRuntimeHeader] == runtimeID.uuidString)
    }

    @Test("#201: claude -p gets the FULL manual as --append-system-prompt (parity with the API agent)")
    func fullManualAppended() {
        // The runtime passes AgentInstructions.serverInstructions; verify that IS the full manual and
        // still carries the presentation contract, so nothing is lost by switching off presentationContract.
        let manual = AgentInstructions.serverInstructions
        #expect(manual.contains(AgentInstructions.presentationContract))
        #expect(manual.count > AgentInstructions.presentationContract.count * 2)
        #expect(manual.contains("On a production task, resume, or phase transition, use get_production_knowledge"))
        #expect(manual.contains("record cut handles and director pattern in the Brief"))
        // And the args builder emits it verbatim.
        let cfg = ClaudeCodeLaunchConfig(workingDirectory: URL(fileURLWithPath: "/tmp/proj"), appendSystemPrompt: manual)
        #expect(valueAfter("--append-system-prompt", ClaudeCodeLaunch.arguments(cfg)) == manual)
    }

    @Test func resumedChatsRenderTheCurrentSystemPromptWhereTheCLISupportsIt() {
        func args(_ version: String?) -> [String] {
            ClaudeCodeLaunch.arguments(ClaudeCodeLaunchConfig(workingDirectory: URL(fileURLWithPath: "/tmp/proj"),
                appendSystemPrompt: "manual", resumeSessionId: "11111111-2222-3333-4444-555555555555", cliVersion: version))
        }
        for version in ["2.1.267", "2.1.351", "2.2.0", "3.0"] {
            #expect(valueAfter("--system-prompt-snapshot", args(version)) == "off", "\(version)")
        }
        for version: String? in [nil, "2.1.266", "2.0.999", "2.1", "beta"] {
            #expect(!args(version).contains("--system-prompt-snapshot"), "\(String(describing: version))")
        }
    }

    @Test func aResumedChatStartsWithTheChosenModel() {
        let args = ClaudeCodeLaunch.arguments(ClaudeCodeLaunchConfig(workingDirectory: URL(fileURLWithPath: "/tmp/proj"),
            model: ClaudeCodeModel.preferred.rawValue, resumeSessionId: "11111111-2222-3333-4444-555555555555"))
        #expect(valueAfter("--model", args) == "opus")
        #expect(valueAfter("--resume", args) == "11111111-2222-3333-4444-555555555555")
    }

    @Test func anUnknownVersionIsNeitherOldNorNew() {
        let minimum = ClaudeCodeLaunch.currentOpusMinimumVersion
        #expect(ClaudeCodeLaunch.isVersion("2.1.353", atLeast: minimum) == false)
        #expect(ClaudeCodeLaunch.isVersion("2.1.354", atLeast: minimum) == true)
        for version in [nil, "", "beta"] { #expect(ClaudeCodeLaunch.isVersion(version, atLeast: minimum) == nil) }
    }

    @Test func coreFlagsArePresent() {
        let cfg = ClaudeCodeLaunchConfig(workingDirectory: URL(fileURLWithPath: "/tmp/proj"))
        let args = ClaudeCodeLaunch.arguments(cfg)
        #expect(args.contains("-p"))
        #expect(valueAfter("--input-format", args) == "stream-json")
        #expect(valueAfter("--output-format", args) == "stream-json")
        #expect(args.contains("--verbose"))   // required by --print + stream-json, else claude exits silently
        #expect(args.contains("--include-partial-messages"))
        #expect(args.contains("--strict-mcp-config"))
        #expect(valueAfter("--permission-mode", args) == "bypassPermissions")
        #expect(valueAfter("--tools", args) == "Read")
        #expect(valueAfter("--setting-sources", args) == "project,local")
        #expect(valueAfter("--add-dir", args) == "/tmp/proj")
        #expect(valueAfter("--mcp-config", args)?.contains("19789") == true)
    }

    @Test func settingSourcesRemainConfigurable() {
        let cfg = ClaudeCodeLaunchConfig(
            workingDirectory: URL(fileURLWithPath: "/tmp/proj"),
            settingSources: "user,project,local"
        )
        let args = ClaudeCodeLaunch.arguments(cfg)
        #expect(valueAfter("--permission-mode", args) == "bypassPermissions")
        #expect(valueAfter("--tools", args) == "Read")
        #expect(valueAfter("--setting-sources", args) == "user,project,local")
    }

    @Test func settingSourcesOmittedWhenEmpty() {
        let cfg = ClaudeCodeLaunchConfig(workingDirectory: URL(fileURLWithPath: "/tmp/proj"), settingSources: "")
        #expect(!ClaudeCodeLaunch.arguments(cfg).contains("--setting-sources"))
    }

    @Test func pluginDirectoriesAppendedInOrder() {
        let cfg = ClaudeCodeLaunchConfig(
            workingDirectory: URL(fileURLWithPath: "/tmp/proj"),
            pluginDirectories: [URL(fileURLWithPath: "/core"), URL(fileURLWithPath: "/musicvideo")]
        )
        let args = ClaudeCodeLaunch.arguments(cfg)
        let pluginValues = args.indices.filter { args[$0] == "--plugin-dir" }.map { args[$0 + 1] }
        #expect(pluginValues == ["/core", "/musicvideo"])
    }

    @Test func allowedToolsJoinedWhenPresent() {
        let cfg = ClaudeCodeLaunchConfig(
            workingDirectory: URL(fileURLWithPath: "/tmp/proj"),
            allowedTools: ["mcp__nexgen", "mcp__plugin:musicvideo:musicvideo"]
        )
        let args = ClaudeCodeLaunch.arguments(cfg)
        #expect(valueAfter("--allowedTools", args) == "mcp__nexgen mcp__plugin:musicvideo:musicvideo")
    }

    @Test func allowedToolsOmittedWhenEmpty() {
        let cfg = ClaudeCodeLaunchConfig(workingDirectory: URL(fileURLWithPath: "/tmp/proj"))
        #expect(!ClaudeCodeLaunch.arguments(cfg).contains("--allowedTools"))
    }

    @Test func resumeTakesPrecedenceOverSessionId() {
        let cfg = ClaudeCodeLaunchConfig(
            workingDirectory: URL(fileURLWithPath: "/tmp/proj"),
            sessionId: "new-uuid",
            resumeSessionId: "old-uuid"
        )
        let args = ClaudeCodeLaunch.arguments(cfg)
        #expect(valueAfter("--resume", args) == "old-uuid")
        #expect(!args.contains("--session-id"))
    }

    @Test func sessionIdUsedWhenNoResume() {
        let cfg = ClaudeCodeLaunchConfig(
            workingDirectory: URL(fileURLWithPath: "/tmp/proj"),
            sessionId: "new-uuid"
        )
        let args = ClaudeCodeLaunch.arguments(cfg)
        #expect(valueAfter("--session-id", args) == "new-uuid")
        #expect(!args.contains("--resume"))
    }

    @Test func userMessageLineRoundTrips() {
        let line = ClaudeCodeLaunch.userMessageLine("place the clip at frame 0")
        let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8), options: [])) as? [String: Any]
        #expect(obj?["type"] as? String == "user")
        let message = obj?["message"] as? [String: Any]
        let content = message?["content"] as? [[String: Any]]
        #expect(content?.first?["text"] as? String == "place the clip at frame 0")
    }

    @Test("an attached image rides along as an image block after the text — reaches the subprocess")
    func userMessageLineCarriesImageBlocks() {
        let image: [String: Any] = ["type": "image",
                                    "source": ["type": "base64", "media_type": "image/png", "data": "QUJD"]]
        let line = ClaudeCodeLaunch.userMessageLine("what is in this screenshot?", imageBlocks: [image])
        let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8), options: [])) as? [String: Any]
        let content = (obj?["message"] as? [String: Any])?["content"] as? [[String: Any]]
        #expect(content?.count == 2)
        #expect(content?.first?["text"] as? String == "what is in this screenshot?")
        #expect(content?.last?["type"] as? String == "image")
        let source = content?.last?["source"] as? [String: Any]
        #expect(source?["media_type"] as? String == "image/png")
        #expect(source?["data"] as? String == "QUJD")
    }
}

@Suite("ClaudeCodeLocator")
struct ClaudeCodeLocatorTests {

    @Test func candidatePathsPriorityOrder() {
        let paths = ClaudeCodeLocator.candidatePaths(home: "/Users/x", path: "/usr/bin:/bin")
        #expect(paths.first == "/Users/x/.claude/local/claude")
        #expect(paths.contains("/usr/bin/claude"))
        #expect(paths.contains("/bin/claude"))
        #expect(paths.contains("/Users/x/.local/bin/claude"))
        #expect(paths.contains("/opt/homebrew/bin/claude"))
        #expect(paths.contains("/usr/local/bin/claude"))
    }

    @Test func candidatePathsToleratesNilPath() {
        let paths = ClaudeCodeLocator.candidatePaths(home: "/Users/x", path: nil)
        #expect(paths.first == "/Users/x/.claude/local/claude")
        #expect(paths.contains("/Users/x/.local/bin/claude"))
        #expect(paths.contains("/opt/homebrew/bin/claude"))
    }

    @Test("the native installer's launcher wins over a leftover Homebrew or npm shim")
    func nativeInstallerPrecedesHomebrew() throws {
        let paths = ClaudeCodeLocator.candidatePaths(home: "/Users/x", path: "/usr/bin:/bin")
        let native = try #require(paths.firstIndex(of: "/Users/x/.local/bin/claude"))
        let homebrew = try #require(paths.firstIndex(of: "/opt/homebrew/bin/claude"))
        #expect(native < homebrew)
    }

    @Test("a Finder-launched PATH still finds the native installer's symlinked launcher")
    func locateOnlyFindsNativeInstallerOutsideAppPath() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let versions = home.appendingPathComponent(".local/share/claude/versions", isDirectory: true)
        let bin = home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: versions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let binary = versions.appendingPathComponent("2.1.300")
        FileManager.default.createFile(
            atPath: binary.path,
            contents: Data("#!/bin/sh\n".utf8),
            attributes: [.posixPermissions: 0o755]
        )
        let launcher = bin.appendingPathComponent("claude")
        try FileManager.default.createSymbolicLink(at: launcher, withDestinationURL: binary)

        let found = ClaudeCodeLocator.locateOnly(
            environment: ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        )
        #expect(found?.path == launcher.path)
    }

    @Test func runtimePathAppendsInstallDirectoriesOnce() {
        let path = ClaudeCodeLocator.runtimePath(existing: "/usr/bin:/opt/homebrew/bin::/bin", home: "/Users/x")
        #expect(path == "/usr/bin:/opt/homebrew/bin:/bin:/Users/x/.local/bin:/usr/local/bin")
        #expect(ClaudeCodeLocator.runtimePath(existing: nil, home: "/Users/x")
            == "/Users/x/.local/bin:/opt/homebrew/bin:/usr/local/bin")
    }

    @Test("the runtime PATH and the status check search the same directories")
    func runtimePathMatchesLocatorCandidates() {
        let path = ClaudeCodeLocator.runtimePath(existing: "/usr/bin:/bin", home: "/Users/x")
        let candidates = ClaudeCodeLocator.candidatePaths(home: "/Users/x", path: "/usr/bin:/bin")
        for dir in path.split(separator: ":") {
            #expect(candidates.contains("\(dir)/claude"))
        }
    }

    @Test func parseVersionExtractsSemver() {
        #expect(ClaudeCodeLocator.parseVersion("2.1.191 (Claude Code)") == "2.1.191")
        #expect(ClaudeCodeLocator.parseVersion("  2.1.191\n") == "2.1.191")
        #expect(ClaudeCodeLocator.parseVersion("2.1") == "2.1")
    }

    @Test func parseVersionRejectsGarbage() {
        #expect(ClaudeCodeLocator.parseVersion("not a version") == nil)
        #expect(ClaudeCodeLocator.parseVersion("v2.1.0") == nil)
        #expect(ClaudeCodeLocator.parseVersion("") == nil)
    }

    @Test func locateExecutableFindsExecutableFile() throws {
        let dir = FileManager.default.temporaryDirectory
        let exe = dir.appendingPathComponent("claude-\(UUID().uuidString)")
        FileManager.default.createFile(
            atPath: exe.path,
            contents: Data("#!/bin/sh\n".utf8),
            attributes: [.posixPermissions: 0o755]
        )
        defer { try? FileManager.default.removeItem(at: exe) }

        let found = ClaudeCodeLocator.locateExecutable(candidates: ["/no/such/claude", exe.path])
        #expect(found?.path == exe.path)
    }

    @Test func locateExecutableReturnsNilWhenNoneExist() {
        #expect(ClaudeCodeLocator.locateExecutable(candidates: ["/no/such/claude"]) == nil)
    }
}

@Suite("Agent backend preference")
struct AgentBackendPreferenceTests {
    @Test func onlyASelectablePreferenceReplacesTheDefault() throws {
        let suite = "AgentBackendPreferenceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(AgentBackendPreference.selected(in: defaults) == .anthropicAPI)
        defaults.set(AgentBackend.claudeCode.rawValue, forKey: AgentBackendPreference.key)
        #expect(AgentBackendPreference.selected(in: defaults) == .claudeCode)
        defaults.set(AgentBackend.codexAppServer.rawValue, forKey: AgentBackendPreference.key)
        #expect(AgentBackendPreference.selected(in: defaults) == .anthropicAPI)
        #expect(!AgentBackend.selectableCases.contains(.codexAppServer))
    }
}
