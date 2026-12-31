import AppKit
import NexGenEngine

@MainActor
enum ProductionSanityOwnerAcceptance {
    static func run(output: URL) async throws -> [String: Any] {
        guard WorkspaceUIAcceptance.isRequested else { throw GateBlocked("Sanity acceptance requires its isolated native process.") }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let runtime = ProductionRepairAcceptanceRuntime()
        let context = try await ProductionPlanningAcceptanceFixture.makePromotion(withPerformer: true, agentService: runtime.service())
        defer { context.editor.agentService.cancel(); context.document.close() }
        let editor = context.editor, root = context.dataRoot
        NSDocumentController.shared.addDocument(context.document)
        if context.document.windowControllers.isEmpty { context.document.makeWindowControllers() }
        guard let window = context.document.windowControllers.compactMap({ $0 as? EditorWindowController }).first?.window else {
            throw GateBlocked("The Sanity document has no actual editor window.")
        }
        window.setContentSize(AppTheme.Window.projectMin)
        context.document.showWindows(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "sanity-owner")
        await editor.refreshEngineState()
        try await driver.click("editor.workspace.production", in: window, enabled: false)
        let initial = try await projection(root)
        guard let target = initial.shots.first else { throw GateBlocked("The actual plan has no shot to inspect.") }
        let invalidProposal = try await proposal(in: context, missingAnchor: true)
        try await ProductionPlanningAcceptanceFixture.run("write_shotlist", args: ["origin": "agentRevision",
            "proposal": try ProductionPlanningAcceptanceFixture.object(invalidProposal)], in: context)
        let invalid = try await projection(root)
        try await ProductionV2PlanningAcceptance.selectPhase("shotlist", context: context, driver: driver)
        try await ProductionV2PlanningAcceptance.approve("shotlist", artifact: ProductionPlanProjectionV1.versionPath(invalid.header.revision),
            next: "sanity", context: context, driver: driver)
        let run = await context.executor.execute(name: "run_sanity", args: [:])
        guard !run.isError, run.turnDisposition == .continueTurn else {
            throw GateBlocked("The actual Sanity audit did not complete: " + text(run))
        }
        let report = try await audit(root)
        guard report.errors.count == 1, report.errors.first?.code == "BLOCKING_ANCHOR_MISSING",
              report.errors.first?.shotId == target.id else {
            throw GateBlocked("The deliberate missing blocking anchor did not produce exactly its actual deterministic finding: "
                + report.errors.map { $0.code + "@" + ($0.shotId ?? "plan") }.joined(separator: ", "))
        }
        try await preserve(context: context, output: output, name: "blocked", projection: invalid)
        try await ProductionV2PlanningAcceptance.selectPhase("sanity", context: context, driver: driver)
        let finding = "sanity.finding.BLOCKING_ANCHOR_MISSING." + target.id
        try await driver.wait("actual blocking Sanity finding") { driver.text(finding, in: window)?.hasPrefix("error:") == true }
        try await driver.reveal(finding, in: window)
        try await driver.wait("Sanity approval unavailable") {
            driver.state("pipeline.overview.dock.diagnostics", in: window) == true
                && driver.text("pipeline.overview.dock.status", in: window) == "Incomplete"
                && WorkspaceUIAcceptance.probeFrame(identifier: "pipeline.overview.approve.sanity", in: window) == nil
        }
        try driver.visible([finding, "pipeline.overview.dock.continue"], in: window)
        try driver.capture("blocking-finding", target: window)
        try await driver.click(finding, in: window, enabled: false)
        guard editor.inspectedObject == .shot(target.id) else { throw GateBlocked("The native finding did not inspect its actual shot.") }
        guard WorkspaceUIAcceptance.probeFrame(identifier: "pipeline.overview.approve.sanity", in: window) == nil else {
            throw GateBlocked("Inspecting the finding offered to approve the unresolved Sanity error.")
        }
        let before = try await gateBytes(root)
        guard let home = editor.workingRoot else { throw GateBlocked("The Sanity working copy disappeared.") }
        var refused = false
        do {
            try await NativeGateWriter.approve(projectDir: home, phase: "sanity", declaredPack: nil,
                declaredProductionContract: .current, editor: editor, executionCoordinator: editor.pipelinePhaseRunCoordinator)
        } catch { refused = true }
        guard refused, try await gateBytes(root) == before else { throw GateBlocked("Sanity approved its actual unresolved error.") }
        try before.write(to: output.appendingPathComponent("refused-gates.yaml"), options: .atomic)
        let script = try await Task.detached { try PlanningWriterIO.script(dataRoot: root) }.value
        let scriptBefore = try await Task.detached { try Data(contentsOf: ProjectLocalFile.resolve(ScriptV1.currentPath, dataRoot: root)) }.value
        let wrongPhase = await context.executor.execute(name: "write_script", args: ["origin": "agentRevision",
            "summary": script.summary, "scenes": try ProductionPlanningAcceptanceFixture.object(script.scenes)])
        let scriptAfter = try await Task.detached { try Data(contentsOf: ProjectLocalFile.resolve(ScriptV1.currentPath, dataRoot: root)) }.value
        guard wrongPhase.isError, scriptAfter == scriptBefore, try await gateBytes(root) == before else {
            throw GateBlocked("The wrong-phase writer changed canonical Script or approval bytes.")
        }
        let refusal = text(wrongPhase)
        guard refusal.contains("\"script\""), refusal.contains("\"sanity\""), refusal.contains("current phase") else {
            throw GateBlocked("The valid Script call was not refused by its actual phase capability contract: " + refusal)
        }
        try await rewind(context: context, driver: driver)
        try await selectShot(target.id, editor: editor, driver: driver)
        let selected = AgentTaskSelectionContext.capture(editor: editor)
        guard editor.selectedObjectRevisionTask != nil, selected.planningShotID == target.id,
              selected.planningRevision == invalid.header.revision else {
            throw GateBlocked("The selected shot has no actual scoped revision task: " + (selected.target ?? "no target"))
        }
        // Selecting a shot shows its inspector in the place of the AI activity, which holds the task menu.
        if !editor.productionActivityVisible { try await driver.click("production.ai", in: window) }
        try await driver.wait("AI activity offers a task choice") {
            editor.productionActivityVisible && driver.state("agent.task.choose", in: window) == true
        }
        let fixedProposal = try await proposal(in: context, missingAnchor: false)
        // No apostrophe: macOS may turn a typed one into a typographic one before the order is sent.
        let direction = "Bind the character blocking of this shot to the approved set image; retain its action, source, framing and timing."
        let arguments: [String: Any] = ["origin": "agentRevision", "proposal": try ProductionPlanningAcceptanceFixture.object(fixedProposal)]
        let json = try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
        guard let serialized = String(data: json, encoding: .utf8) else { throw GateBlocked("The scoped revision arguments are not UTF-8.") }
        runtime.arm(serialized, expectedText: direction, tool: "write_shotlist")
        try await driver.menu("agent.task.choose", title: "Revise Selected Object", in: window)
        try await driver.fill("agent.composer.input", value: direction, in: window)
        try driver.visible(["agent.composer.input", "agent.task.run"], in: window)
        try driver.capture("scoped-sanity-correction", target: window)
        let service = editor.agentService, prior = Set(service.messages.map(\.id))
        try await driver.click("agent.task.run", in: window)
        func sentText() -> String? {
            service.messages.first { !prior.contains($0.id) && $0.role == .user && $0.userPresentation?.typedText != nil }?.userPresentation?.typedText
        }
        func correctionState() -> [String: Any] {
            var state: [String: Any] = ["sent": sentText() ?? "nothing", "streaming": service.isStreaming, "completedCalls": runtime.completedCalls]
            state["toolFailure"] = runtime.failure
            state["streamError"] = service.streamError?.localizedDescription
            state["orderRefusal"] = service.workOrderRefusal
            state["nextPhase"] = editor.projectState?.nextPhaseName
            state["runningPhase"] = editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root)
            state["activityVisible"] = editor.productionActivityVisible
            state["stagedTask"] = service.pendingFunction?.title
            state["draftKept"] = service.draft == direction
            state["runEnabled"] = driver.state("agent.task.run", in: window) == true
            state["lastRole"] = service.messages.last?.role.rawValue
            return state
        }
        do {
            try await driver.wait("scoped revision order sent") { sentText() != nil }
            try await driver.wait("actual scoped plan correction", seconds: 45) { !service.isStreaming }
            guard sentText() == direction, runtime.completedCalls == 1, service.streamError == nil else { throw GateBlocked("The native correction failed.") }
        } catch {
            let state = correctionState()
            try? driver.observe("scoped plan correction failed", fields: state)
            try? driver.capture("scoped-sanity-correction-failed", target: window)
            throw GateBlocked(error.localizedDescription + " " + String(describing: state))
        }
        if editor.productionActivityVisible { try await driver.click("production.ai", in: window) }
        try await driver.wait("AI activity closed") { !editor.productionActivityVisible }
        let corrected = try await projection(root)
        guard corrected.header.revision > invalid.header.revision,
              corrected.shots.map(\.id) == invalid.shots.map(\.id), corrected.timings == invalid.timings,
              corrected.shots.first?.blocking.first?.anchorAssetID != nil else { throw GateBlocked("The correction lost canonical shot identity or timing.") }
        try await ProductionV2PlanningAcceptance.approve("shotlist", artifact: ProductionPlanProjectionV1.versionPath(corrected.header.revision),
            next: "sanity", context: context, driver: driver)
        try await ProductionPlanningAcceptanceFixture.prepareImportedSanity(in: context)
        let clean = try await audit(root)
        guard clean.errors.isEmpty else { throw GateBlocked("The actual repaired Sanity report still has errors: " + clean.errors.map(\.code).joined(separator: ", ")) }
        try await ProductionV2PlanningAcceptance.selectPhase("sanity", context: context, driver: driver)
        try await ProductionV2PlanningAcceptance.approve("sanity", artifact: PipelineLayout.sanityReportFile,
            next: "frames", context: context, driver: driver)
        try await preserve(context: context, output: output, name: "repaired", projection: corrected)
        let result: [String: Any] = ["schema": "sanity-owner-acceptance/v1", "shotID": target.id,
            "blockedRevision": invalid.header.revision, "repairedRevision": corrected.header.revision,
            "finding": "BLOCKING_ANCHOR_MISSING", "actualFindingInspected": true,
            "nativeApprovalRefused": refused, "gateBytesUnchangedOnRefusal": true,
            "wrongPhaseTool": "write_script", "wrongPhaseRefusal": refusal,
            "canonicalScriptUnchanged": scriptAfter == scriptBefore, "actualScopedCorrection": true,
            "runtimeToolCalls": runtime.completedCalls, "sanityToolSucceeded": !run.isError && run.turnDisposition == .continueTurn,
            "repairedErrors": clean.errors.count, "nextPhase": editor.projectState?.nextPhaseName ?? "missing",
            "transport": "isolated deterministic response through actual host ToolExecutor", "semanticModelQualityClaim": false,
            "providerGenerations": 0]
        try driver.record("actual Sanity repaired", fields: result)
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("sanity-result.json"), options: .atomic)
        return result
    }

    private static func proposal(in context: ProductionPlanningAcceptanceFixture.Context,
                                 missingAnchor: Bool) async throws -> PipelineProductionPlanWriter.Proposal {
        let root = context.dataRoot
        let (plan, preparation, approvedSet) = try await Task.detached {
            (try ProductionPlanningLineageV2.projection(dataRoot: root),
             try PipelineShotPlanningPromotionStore.requirePreparation(dataRoot: root),
             try PipelineShotPlanningPromotionStore.availableAssets(dataRoot: root).first { $0.path == "production_design/refs/lighting.png" })
        }.value
        guard let set = approvedSet else { throw GateBlocked("The approved set image is not prepared.") }
        let shots = plan.shots.map { shot in
            let value = ExecutionShotV1(id: shot.id, sourceMode: shot.sourceMode, startState: shot.startState,
                endState: shot.endState, primaryAction: shot.primaryAction, camera: shot.camera,
                blocking: shot.blocking.map {
                    .init(entityID: $0.entityID, anchorAssetID: missingAnchor ? nil : set.id, relation: $0.relation)
                },
                timedActionBeats: shot.timedActionBeats, continuityLocks: shot.continuityLocks,
                transitionIntent: shot.transitionIntent, renderability: shot.renderability, risks: shot.risks,
                rescue: shot.rescue, acceptance: shot.acceptance, generationRequirement: shot.generationRequirement)
            return PipelineProductionPlanWriter.ShotProposal(execution: value, nativeDurationTicks: nil,
                sourceInTicks: 0, sourceInputRange: nil, coreInputs: .init(), referenceDemands: [],
                selectedModelID: nil, selectedOffering: nil)
        }
        return .init(expectedDraftFingerprint: preparation.draft.sha256,
            expectedAssetGraphFingerprint: preparation.graph.sha256, shots: shots,
            sceneContinuity: try ProductionPlanningAcceptanceFixture.sceneContinuity(in: context))
    }

    private static func rewind(context: ProductionPlanningAcceptanceFixture.Context,
                               driver: ProductionVisualSourcesDriver) async throws {
        try await driver.wait("idle before Shot List rewind") { !context.editor.agentService.isStreaming }
        try await ProductionV2PlanningAcceptance.selectPhase("shotlist", context: context, driver: driver)
        try await ProductionChronologyOwnerAcceptance.confirmRevision("Rewind to Shot List", phase: "shotlist", context: context, driver: driver)
        try await driver.wait("Shot List actually pending") { context.editor.projectState?.nextPhaseName == "shotlist" }
        try await ProductionV2PlanningAcceptance.selectPhase("shotlist", context: context, driver: driver)
    }

    /// The Shot List's tasks follow the shot selected in it, not the object a Sanity finding inspected.
    private static func selectShot(_ id: String, editor: EditorViewModel, driver: ProductionVisualSourcesDriver) async throws {
        let tile = "production.plan.select." + id
        try await driver.wait("Shot List shows the shot " + id, seconds: 30) {
            WorkspaceUIAcceptance.probeFrame(identifier: tile, in: driver.window) != nil
        }
        try await driver.click(tile, in: driver.window)
        try await driver.wait("Shot List selects the shot " + id) {
            editor.productionPlanSelection?.shotID == id && editor.productionPlanSelection?.reloading == false
                && driver.text("production.plan.inputs." + id, in: driver.window) != nil
        }
    }

    private static func projection(_ root: URL) async throws -> ProductionPlanProjectionV1 {
        try await Task.detached { try ProductionPlanningLineageV2.projection(dataRoot: root) }.value
    }

    private static func audit(_ root: URL) async throws -> SanityArtifact {
        try await Task.detached { try SanityArtifactStore.load(dataRoot: root) }.value
    }

    private static func gateBytes(_ root: URL) async throws -> Data {
        try await Task.detached { try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) }.value
    }

    private static func preserve(context: ProductionPlanningAcceptanceFixture.Context, output: URL,
                                 name: String, projection: ProductionPlanProjectionV1) async throws {
        let root = context.dataRoot
        try await Task.detached {
            for (suffix, path) in [(".v5.yaml", ProductionPlanProjectionV1.versionPath(projection.header.revision)),
                                   ("-sanity.json", PipelineLayout.sanityReportFile), ("-gates.yaml", PipelineLayout.gatesFile)] {
                let source = try ProjectLocalFile.resolve(path, dataRoot: root)
                try Data(contentsOf: source).write(to: output.appendingPathComponent(name + suffix), options: .atomic)
            }
            let raw = try Data(contentsOf: ProjectLocalFile.resolve(ProductionPlanProjectionV1.versionPath(projection.header.revision), dataRoot: root))
            let representation: [String: Any] = ["sourceSHA256": FileDigest.sha256(of: raw),
                "projection": try JSONSerialization.jsonObject(with: PlanningWriterIO.json(projection))]
            try JSONSerialization.data(withJSONObject: representation, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent(name + "-projection.json"), options: .atomic)
        }.value
    }

    private static func text(_ result: ToolResult) -> String {
        result.content.compactMap { if case .text(let value) = $0 { value } else { nil } }.joined(separator: "\n")
    }
}
