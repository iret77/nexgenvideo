import AppKit
import NexGenEngine

@MainActor
enum EmbeddedProductionToolsAcceptance {
    static func run(output: URL, scale: Double) async throws -> [String: Any] {
        let environment = ProcessInfo.processInfo.environment
        guard WorkspaceUIAcceptance.isRequested, environment["GITHUB_ACTIONS"] == "true",
              let home = environment["CFFIXED_USER_HOME"], home == environment["HOME"],
              let temporary = environment["RUNNER_TEMP"], home.hasPrefix(temporary + "/"), scale == 1.5 else {
            throw failed("Use the isolated Actions home at 150% interface scale.")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let transport = EmbeddedProductionToolsTransport(output: output)
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { backend in backend == .claudeCode ? transport.adapter() : nil },
            runtimeReadinessOverride: { nil }, apiKeyLoader: { nil })
        service.reviewChildRuntimeFactory = { _ in throw failed("This case must stop before page-review execution.") }
        var driver: ProductionVisualSourcesDriver?
        var ownedServer: MCPService?
        var context: ProductionPlanningAcceptanceFixture.Context?
        do {
            let fixture = try await AgentReviewChildOwnerFixture.make(service: service, count: 2,
                prepareAssets: { current in
                    context = current
                    let document = current.document
                    NSDocumentController.shared.addDocument(document)
                    AppState.shared.showEditor(for: document)
                    guard let window = document.windowControllers.first?.window else { throw failed("The actual document did not open.") }
                    window.setContentSize(AppTheme.Window.projectMin)
                    window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
                    let native = ProductionVisualSourcesDriver(window: window, output: output, name: "embedded-production-tools")
                    driver = native
                    MCPService.isEnabledPreference = true
                    if AppState.shared.mcpService == nil {
                        AppState.shared.startMCPService()
                        ownedServer = AppState.shared.mcpService
                    }
                    try await native.wait("actual existing MCP endpoint") {
                        AppState.shared.mcpService?.isRunning == true || AppState.shared.mcpService?.lastError != nil
                    }
                    guard AppState.shared.mcpService?.isRunning == true else { throw failed("The existing MCP service could not start.") }
                    try await ProductionV2PlanningAcceptance.selectPhase("bible", context: current, driver: native)
                    guard current.editor.projectState?.nextPhaseName == "bible" else { throw failed("References is not current.") }
                    let board = try PlanningWriterIO.storyboard(dataRoot: current.dataRoot)
                    let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: current.dataRoot, storyboard: board)
                    let paths = Set(draft.shots.compactMap { $0.source?.path }).sorted()
                    guard !paths.isEmpty else { throw failed("The fixture has no real imported source.") }
                    try await turn([.init(name: "prepare_production_assets", arguments: ["assets": paths.map {
                        ["path": $0, "modality": "video", "allowed_use_ids": []] as [String: Any]
                    }])], service: service, transport: transport, driver: native)
                    let prepared = try PipelineShotPlanningPromotionStore.requirePreparation(dataRoot: current.dataRoot)
                    try PlanningWriterIO.json(prepared).write(to: output.appendingPathComponent("asset-preparation.json"))
                    try await snapshot("references-prepared", context: current, output: output)
                    try native.capture("references-prepared", target: window)
                }, writeShotlist: { current in
                    guard let driver, current.editor.projectState?.nextPhaseName == "shotlist",
                          try YAMLArtifactStore(dataRoot: current.dataRoot).load(Gates.self, at: PipelineLayout.gatesFile).get("bible").approved,
                          !FileManager.default.fileExists(atPath: current.dataRoot.appendingPathComponent(ProductionPlanProjectionV1.versionPath(1)).path) else {
                        throw failed("References must be approved and Shot List must not exist before its embedded turn.")
                    }
                    try await snapshot("references-approved", context: current, output: output)
                    let proposal = try ProductionPlanningAcceptanceFixture.productionProposal(in: current)
                    try await ProductionV2PlanningAcceptance.selectPhase("shotlist", context: current, driver: driver)
                    try await turn([.init(name: "write_shotlist", arguments: ["origin": "agentProposal",
                        "proposal": try ProductionPlanningAcceptanceFixture.object(proposal)])],
                        service: service, transport: transport, driver: driver)
                    let projection = try ProductionPlanningLineageV2.projection(dataRoot: current.dataRoot)
                    try projection.requireCurrentInputs(dataRoot: current.dataRoot)
                    guard projection.shots.count == 2, projection.shots.allSatisfy({ $0.sourceMode == .imported }) else {
                        throw failed("The actual embedded writer lost the two planned imported shots.")
                    }
                    let path = ProductionPlanProjectionV1.versionPath(projection.header.revision)
                    try Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: current.dataRoot)).write(to: output.appendingPathComponent("shotlist.yaml"))
                    try PlanningWriterIO.json(projection).write(to: output.appendingPathComponent("shotlist.json"))
                    try await snapshot("shotlist-written", context: current, output: output)
                    try driver.capture("shotlist-written", target: driver.window)
                })
            context = fixture
            guard let driver, fixture.editor.projectState?.nextPhaseName == "render_review" else {
                throw failed("The actual fixture did not reach Render Review.")
            }
            try await ProductionV2PlanningAcceptance.selectPhase("render_review", context: fixture, driver: driver)
            _ = try await ProductionPlanningAcceptanceFixture.waitForNativeReviewInputs(in: fixture)
            guard fixture.editor.renderReviewRun.state == .idle,
                  fixture.editor.renderReviewRun.proposal == nil else { throw failed("A native preparation bypassed the embedded tool under test.") }
            let gatesBefore = try Data(contentsOf: fixture.dataRoot.appendingPathComponent(PipelineLayout.gatesFile))
            try await turn([.init(name: "get_render_review_inputs", arguments: [:])],
                service: service, transport: transport, driver: driver)
            try await driver.wait("host-owned review proposal visible", seconds: 120) {
                driver.text("render-review.agent.approve", in: driver.window) == "Start review"
                    && driver.state("render-review.agent.approve", in: driver.window) == true
            }
            let run = fixture.editor.renderReviewRun
            guard run.state == .awaitingApproval, let proposal = run.proposal, proposal.pageCount > 0,
                  proposal.remainingPages == proposal.pageCount, !proposal.isResume,
                  service.reviewChildRegistry.activeRunID == nil,
                  fixture.editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: fixture.dataRoot) == nil,
                  try Data(contentsOf: fixture.dataRoot.appendingPathComponent(PipelineLayout.gatesFile)) == gatesBefore,
                  try PipelineRenderReviewWriter.loadIfPresent(dataRoot: fixture.dataRoot) == nil else {
                throw failed("The embedded request did not reach the unapproved host-owned review proposal.")
            }
            let manifest = try PlanningWriterIO.read(PipelineRenderReviewManifest.self,
                at: "render-review/manifests/\(proposal.manifestID).v2.json", dataRoot: fixture.dataRoot)
            guard manifest.snapshot.shots.count == 2 else { throw failed("The proposal does not cover the actual Shot List.") }
            try PlanningWriterIO.json(manifest).write(to: output.appendingPathComponent("review-manifest.json"))
            try await snapshot("review-proposed", context: fixture, output: output)
            try await driver.reveal("render-review.agent.approve", in: driver.window)
            try driver.visible(["render-review.agent.approve", "render-review.agent.decline"], in: driver.window)
            try driver.capture("embedded-review-proposal", target: driver.window)
            guard driver.window.contentView?.bounds.size == AppTheme.Window.projectMin,
                  AppTheme.Typography.validatedScale(UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey)) == scale,
                  Set(transport.sessions.compactMap { $0["sessionID"] as? String }).count == 1,
                  transport.completedTurns == 3, transport.failure == nil, service.streamError == nil else {
                throw failed("The actual window, originating session, or embedded turn result differs.")
            }
            let result: [String: Any] = ["scale": scale, "viewport": [driver.window.contentView!.bounds.width, driver.window.contentView!.bounds.height],
                "backend": service.backend.rawValue, "liveAgent": false, "cliProcess": false,
                "scope": "Actual AgentService host context, ClaudeCodeRuntimeAdapter, ClaudeStreamDecoder and MCPService HTTP/SDK dispatch. Controlled readiness, two-shot imported fixture and deterministic CLI-format model responses; no installed CLI discovery, inference, provider generation or semantic image-quality claim. Host-owned review proposal only; page/synthesis execution remains covered by the existing child-review acceptance.",
                "turns": transport.completedTurns, "manifestID": proposal.manifestID, "pageCount": proposal.pageCount,
                "reviewState": run.state.rawValue, "native": driver.result()]
            try EmbeddedProductionToolsTransport.write(result, to: output.appendingPathComponent("embedded-tools-result.json"))
            await transport.close()
            if let ownedServer { await ownedServer.stop() }
            fixture.document.close()
            return result
        } catch {
            driver?.failure(error)
            service.cancel()
            await transport.close()
            if let ownedServer { await ownedServer.stop() }
            context?.document.close()
            throw error
        }
    }

    private static func turn(_ operations: [EmbeddedProductionToolsTransport.Operation], service: AgentService,
                             transport: EmbeddedProductionToolsTransport, driver: ProductionVisualSourcesDriver) async throws {
        transport.operations = operations
        let before = transport.completedTurns
        guard service.send(text: "Continue the current production phase.", mentions: [], hidden: true) else {
            throw failed("The originating embedded turn was refused: " + String(describing: service.composerBlocker))
        }
        try await driver.wait("actual embedded MCP turn", seconds: 150) {
            !service.isStreaming && (transport.completedTurns > before || service.streamError != nil || transport.failure != nil)
        }
        guard transport.completedTurns == before + 1, transport.failure == nil, service.streamError == nil else {
            throw failed(transport.failure ?? "The real embedded adapter did not complete its MCP operation.")
        }
        await service.editor?.refreshEngineState()
    }

    private static func snapshot(_ name: String, context: ProductionPlanningAcceptanceFixture.Context, output: URL) async throws {
        await context.editor.refreshEngineState()
        let gates = try YAMLArtifactStore(dataRoot: context.dataRoot).load(Gates.self, at: PipelineLayout.gatesFile)
        try EmbeddedProductionToolsTransport.write(["nextPhase": context.editor.projectState?.nextPhaseName ?? "complete",
            "gates": try ProductionPlanningAcceptanceFixture.object(gates),
            "shotlistExists": FileManager.default.fileExists(atPath: context.dataRoot.appendingPathComponent(ProductionPlanProjectionV1.versionPath(1)).path)],
            to: output.appendingPathComponent(name + ".json"))
    }

    private static func failed(_ message: String) -> GateBlocked { GateBlocked("Embedded production tools acceptance: " + message) }
}
