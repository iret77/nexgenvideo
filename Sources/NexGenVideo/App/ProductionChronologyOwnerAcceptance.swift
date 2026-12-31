import AppKit
import NexGenEngine

@MainActor
enum ProductionChronologyOwnerAcceptance {
    enum Defect: String, CaseIterable {
        case unknownOrder, discontinuity, unresolvedDecision

        var diagnostic: String {
            switch self {
            case .unknownOrder: "treatmentCausality.state.unknownOrder"
            case .discontinuity: "treatmentCausality.state.discontinuity"
            case .unresolvedDecision: "treatmentCausality.unresolvedDecisions"
            }
        }
    }

    static func run(output: URL) async throws -> [String: Any] {
        guard WorkspaceUIAcceptance.isRequested else { throw GateBlocked("Chronology acceptance requires its isolated native process.") }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let runtime = ProductionRepairAcceptanceRuntime()
        let context = try await ProductionPlanningAcceptanceFixture.makeScript(agentService: runtime.service())
        defer { context.editor.agentService.cancel(); context.document.close() }
        NSDocumentController.shared.addDocument(context.document)
        if context.document.windowControllers.isEmpty { context.document.makeWindowControllers() }
        guard let window = context.document.windowControllers.compactMap({ $0 as? EditorWindowController }).first?.window else {
            throw GateBlocked("The chronology document has no actual editor window.")
        }
        window.setContentSize(AppTheme.Window.projectMin)
        context.document.showWindows(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "chronology-owner")
        let editor = context.editor, root = context.dataRoot
        await editor.refreshEngineState()
        try await driver.click("editor.workspace.production", in: window, enabled: false)
        try await rewindTreatment(context: context, driver: driver)
        var evidence: [[String: Any]] = []
        for defect in Defect.allCases {
            let prior = try await graph(root)
            let defectRevision = prior.header.revision + 1
            let instruction = "Keep both wall changes, but prepare the explicit " + defect.rawValue + " draft for review."
            runtime.arm(try arguments(defect: defect), expectedText: instruction)
            try await revise(instruction, context: context, driver: driver, revision: defectRevision)
            let invalid = try await graph(root, approval: false)
            guard invalid.header.revision == defectRevision else { throw GateBlocked("The native revision did not create its next immutable Treatment revision.") }
            let gateBefore = try await gates(root)
            try await preserve(invalid, root: root, output: output.appendingPathComponent(defect.rawValue), stage: "draft")
            let failure: String
            do {
                _ = try await graph(root)
                throw GateBlocked("The independent chronology reader accepted the deliberately unresolved draft.")
            } catch let error as ProductionPlanningError {
                guard case .invalid(let reason) = error, reason == defect.diagnostic else { throw error }
                failure = reason
            }
            try await driver.wait("native chronology refusal") {
                driver.state("pipeline.overview.dock.diagnostics", in: window) == true
                    && driver.text("pipeline.overview.dock.status", in: window) == "Incomplete"
                    && WorkspaceUIAcceptance.probeFrame(identifier: "pipeline.overview.approve.treatment", in: window) == nil
            }
            try await press("pipeline.overview.dock.diagnostics", in: window, driver: driver)
            func diagnosticWindow() -> NSWindow? {
                NSApp.windows.first {
                    $0.isVisible && driver.text("pipeline.overview.dock.diagnostic-text", in: $0)?.contains(failure) == true
                }
            }
            try await driver.wait("actual chronology diagnostic") { diagnosticWindow() != nil }
            guard let details = diagnosticWindow() else { throw GateBlocked("The chronology diagnostic disappeared.") }
            try driver.capture("blocked-" + defect.rawValue, target: details)
            try await driver.click("pipeline.overview.dock.diagnostics-done", in: details)
            try await driver.wait("diagnostic dismissed") { diagnosticWindow() == nil && window.isKeyWindow }
            guard let home = editor.workingRoot else { throw GateBlocked("The chronology working copy disappeared.") }
            var denied = false
            do {
                try await NativeGateWriter.approve(projectDir: home, phase: "treatment", declaredPack: nil,
                    declaredProductionContract: .current, editor: editor, executionCoordinator: editor.pipelinePhaseRunCoordinator)
            } catch { denied = true }
            guard denied, try await gates(root) == gateBefore else { throw GateBlocked("The independent gate path mutated approval for an invalid chronology.") }
            try gateBefore.write(to: output.appendingPathComponent(defect.rawValue).appendingPathComponent("refused-gates.yaml"), options: .atomic)
            let correction = "Order the red wall change before the blue change, preserve the intervening red state, and resolve the world-time decision."
            runtime.arm(try arguments(defect: nil), expectedText: correction)
            try await revise(correction, context: context, driver: driver, revision: defectRevision + 1)
            let repaired = try await graph(root)
            guard repaired.header.revision == defectRevision + 1,
                  repaired.beats.map(\.id) == invalid.beats.map(\.id), repaired.stateChanges.count == 2,
                  repaired.stateChanges[0].after == repaired.stateChanges[1].before,
                  repaired.unresolvedDecisions.isEmpty else { throw GateBlocked("The native correction lost story identity, state persistence or its explicit decision.") }
            try await driver.wait("repaired Treatment can be approved") { driver.state("pipeline.overview.approve.treatment", in: window) == true }
            let beforeApproval = Set(editor.agentService.messages.map(\.id))
            let lineage = try FileDigest.sha256(of: root.appendingPathComponent(PipelineLayout.lineageFile))
            try await press("pipeline.overview.approve.treatment", in: window, driver: driver)
            try await driver.wait("repaired Treatment actually approved") {
                editor.projectState?.phases.first(where: { $0.phase == "treatment" })?.approved == true
                    && editor.projectState?.nextPhaseName == "script"
            }
            let persisted = try await Task.detached { try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile) }.value
            let records = editor.agentService.messages.filter { !beforeApproval.contains($0.id) }.flatMap(\.hostStateRecords)
            let gate = persisted.get("treatment")
            guard gate.approved, gate.state == .approved, gate.approvedBy == "user", !persisted.get("script").approved,
                  records.count == 1, records[0].state == .approved, records[0].phase == "treatment",
                  records[0].currentSHA256 == repaired.treatmentReference.sha256,
                  try FileDigest.sha256(of: root.appendingPathComponent(PipelineLayout.lineageFile)) == lineage else {
                throw GateBlocked("The native repair did not approve only the reviewed Treatment and preserve its lineage.")
            }
            try await preserve(repaired, root: root, output: output.appendingPathComponent(defect.rawValue), stage: "repaired")
            let refs = [invalid.treatmentReference, repaired.treatmentReference]
            for reference in refs {
                _ = try await Task.detached { try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: root) }.value
            }
            let row: [String: Any] = ["defect": defect.rawValue, "diagnostic": failure,
                "draftRevision": invalid.header.revision, "repairedRevision": repaired.header.revision,
                "gateBytesUnchangedOnRefusal": true, "actualNativeCorrection": true,
                "actualNativeApproval": gate.approved, "downstreamScriptPending": !persisted.get("script").approved,
                "approvalSHA256": records[0].currentSHA256 ?? "", "lineageSHA256": lineage,
                "draftTreatmentSHA256": invalid.treatmentReference.sha256, "repairedTreatmentSHA256": repaired.treatmentReference.sha256]
            evidence.append(row); try driver.record("chronology repaired " + defect.rawValue, fields: row)
            if defect != Defect.allCases.last { try await rewindTreatment(context: context, driver: driver) }
        }
        try await markNeedsRevision(context: context, driver: driver)
        let result: [String: Any] = ["schema": "chronology-owner-acceptance/v1", "cases": evidence,
            "transport": "isolated deterministic agent responses through actual host ToolExecutor",
            "semanticModelQualityClaim": false, "providerGenerations": 0,
            "runtimeToolCalls": runtime.completedCalls]
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("chronology-result.json"), options: .atomic)
        return result
    }

    private static func markNeedsRevision(context: ProductionPlanningAcceptanceFixture.Context,
                                          driver: ProductionVisualSourcesDriver) async throws {
        let editor = context.editor, root = context.dataRoot
        try await ProductionV2PlanningAcceptance.selectPhase("treatment", context: context, driver: driver)
        try await driver.wait("approved Treatment offers its actual phase actions") {
            editor.projectState?.phases.first(where: { $0.phase == "treatment" })?.approved == true
                && driver.state("pipeline.overview.dock.revise", in: driver.window) == true
        }
        let before = try await gates(root)
        let approvedBefore = try await Task.detached { try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile) }.value.get("treatment").approved
        guard approvedBefore else { throw GateBlocked("Treatment was not canonically approved before Needs revision.") }
        try before.write(to: driver.output.appendingPathComponent("needs-revision-before-gates.yaml"))
        try await confirmRevision("Needs revision", phase: "treatment", context: context, driver: driver)
        try await driver.wait("native Needs revision is reflected in the selected phase") {
            guard let phase = editor.projectState?.phases.first(where: { $0.phase == "treatment" }) else { return false }
            return !phase.approved && phase.state == "needs_revision" && editor.projectState?.nextPhaseName == "treatment"
                && driver.text("pipeline.overview.select.treatment", in: driver.window) == "Needs revision"
                && driver.text("pipeline.overview.dock.status", in: driver.window) == "Needs revision"
                && driver.text("production.phase.header", in: driver.window) == "Needs revision"
        }
        let after = try await gates(root)
        let stored = try await Task.detached { try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile) }.value
        guard !stored.get("treatment").approved, stored.get("treatment").state == .needsRevision,
              !stored.get("script").approved, before != after else { throw GateBlocked("The visible Needs revision state did not match its canonical gates.") }
        try after.write(to: driver.output.appendingPathComponent("needs-revision-after-gates.yaml"))
        try driver.capture("needs-revision-visible", target: driver.window)
        try driver.record("native phase needs revision", fields: ["phase": "treatment", "state": "needs_revision",
            "visibleStatus": driver.text("pipeline.overview.dock.status", in: driver.window) ?? "",
            "nextPhase": editor.projectState?.nextPhaseName ?? "", "approvedBefore": approvedBefore,
            "approvedAfter": stored.get("treatment").approved, "downstreamScriptApproved": stored.get("script").approved,
            "beforeSHA256": FileDigest.sha256(of: before), "afterSHA256": FileDigest.sha256(of: after)])
    }

    private static func rewindTreatment(context: ProductionPlanningAcceptanceFixture.Context,
                                        driver: ProductionVisualSourcesDriver) async throws {
        let editor = context.editor
        try await ProductionV2PlanningAcceptance.selectPhase("treatment", context: context, driver: driver)
        try await confirmRevision("Rewind to Treatment", phase: "treatment", context: context, driver: driver)
        try await driver.wait("explicit rewind persisted") {
            editor.projectState?.nextPhaseName == "treatment" && editor.projectState?.phases.first(where: { $0.phase == "treatment" })?.approved == false
        }
        try await ProductionV2PlanningAcceptance.selectPhase("treatment", context: context, driver: driver)
    }

    static func confirmRevision(_ action: String, phase: String, context: ProductionPlanningAcceptanceFixture.Context,
                                driver: ProductionVisualSourcesDriver) async throws {
        let editor = context.editor, window = driver.window
        try await driver.wait("approved " + phase + " ready to revise") {
            !editor.agentService.isStreaming && editor.shownProductionPhase == phase
                && driver.state("pipeline.overview.dock.revise", in: window) == true
        }
        try await press("pipeline.overview.dock.revise", in: window, driver: driver)
        var observedDialog: NSWindow?
        var observedFrame: NSRect?
        var stableSince = 0.0
        try await driver.wait("focused native revision button stable") {
            guard let dialog = NSApp.keyWindow, dialog.isVisible,
                  (dialog.sheetParent === window && window.attachedSheet === dialog)
                    || (NSApp.modalWindow === dialog && window.isMainWindow) else {
                observedDialog = nil
                return false
            }
            let frames = AppNativeMenuAcceptance.accessibilityButtonFrames(action, in: dialog)
            guard frames.count == 1, let frame = frames.first,
                  NSWindow.windowNumber(at: NSPoint(x: frame.midX, y: frame.midY), belowWindowWithWindowNumber: 0) == dialog.windowNumber
            else {
                observedDialog = nil
                return false
            }
            let now = ProcessInfo.processInfo.systemUptime
            if observedDialog !== dialog || observedFrame != frame {
                observedDialog = dialog
                observedFrame = frame
                stableSince = now
            }
            return now - stableSince >= 0.25
        }
        guard let dialog = observedDialog else { throw GateBlocked("The revision confirmation of " + phase + " disappeared.") }
        try driver.capture("revision-confirmation", target: dialog)
        try AppNativeMenuAcceptance.accessibilityClick(action, in: dialog, driver: driver)
        try await driver.wait("revision confirmation closed") { !dialog.isVisible && window.isKeyWindow }
    }

    /// The dock checks its phase again after a write or a finished turn and locks its buttons meanwhile. A click refused
    /// as disabled sent no input, so it is tried again until the limit.
    private static func press(_ id: String, in window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 30 * NativeAcceptancePatience.factor
        while true {
            try await driver.wait("unlocked " + id, seconds: 30) { driver.state(id, in: window) == true }
            do { return try await driver.click(id, in: window) }
            catch let error as GateBlocked where error == GateBlocked("Control is disabled: " + id)
                && ProcessInfo.processInfo.systemUptime < deadline { continue }
        }
    }

    private static func revise(_ text: String, context: ProductionPlanningAcceptanceFixture.Context,
                               driver: ProductionVisualSourcesDriver, revision: Int) async throws {
        let window = driver.window, root = context.dataRoot
        let service = context.editor.agentService
        let prior = Set(service.messages.map(\.id))
        try await driver.wait("ready to request Treatment changes") {
            driver.state("production.changes", in: window) == true && context.editor.shownProductionPhase == "treatment"
        }
        try await press("production.changes", in: window, driver: driver)
        try await driver.fill("production.note.field", value: text, in: window)
        try await driver.click("production.note.send", in: window)
        try await driver.wait("actual agent Treatment write", seconds: 30) {
            !context.editor.agentService.isStreaming
                && (try? TreatmentCausalityStoreV2.requireCurrent(dataRoot: root, approval: false).header.revision) == revision
        }
        let messages = service.messages.filter { !prior.contains($0.id) }
        let userBlocks = messages.filter { $0.role == .user }.flatMap(\.blocks)
        let orders = messages.filter { $0.role == .user && $0.userPresentation?.typedText != nil }
        let writes = messages.filter { $0.role == .assistant }.flatMap(\.blocks).compactMap { block -> String? in
            if case .toolUse(let id, "write_treatment", _) = block { return id }
            return nil
        }
        let results = userBlocks.compactMap { block -> String? in
            if case .toolResult(let id, _, false) = block { return id }
            return nil
        }
        guard service.streamError == nil, orders.count == 1, orders[0].hidden, orders[0].userPresentation?.typedText == text,
              writes.count == 1, results == writes else {
            throw GateBlocked("The native Treatment note did not produce exactly one successful canonical write.")
        }
    }

    private static func graph(_ root: URL, approval: Bool = true) async throws -> TreatmentCausalityV2 {
        try await Task.detached { try TreatmentCausalityStoreV2.requireCurrent(dataRoot: root, approval: approval) }.value
    }

    private static func gates(_ root: URL) async throws -> Data {
        try await Task.detached { try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) }.value
    }

    private static func preserve(_ graph: TreatmentCausalityV2, root: URL, output: URL, stage: String) async throws {
        try await Task.detached {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let graphPath = TreatmentCausalityV2.versionPath(graph.header.revision)
            let source = try ProjectLocalFile.requireHash(graph.treatmentReference.sha256,
                at: graph.treatmentReference.path, dataRoot: root)
            let files = [(stage + ".v2.json", try Data(contentsOf: ProjectLocalFile.resolve(graphPath, dataRoot: root))),
                         (stage + ".md", try Data(contentsOf: source)),
                         (stage + "-lineage.json", try Data(contentsOf: ProjectLocalFile.resolve(PipelineLayout.lineageFile, dataRoot: root))),
                         (stage + "-gates.yaml", try Data(contentsOf: ProjectLocalFile.resolve(PipelineLayout.gatesFile, dataRoot: root)))]
            for (name, bytes) in files { try bytes.write(to: output.appendingPathComponent(name), options: .atomic) }
        }.value
    }

    private static func arguments(defect: Defect?) throws -> String {
        let body = ["The pale wall changes from dark to red.", "The same wall changes from red to blue."]
        let stateChanges: [[String: Any]] = [
            ["elementID": "wall", "beatID": "beat-red", "causeBeatID": "beat-red", "before": "dark", "after": "red", "excerpt": body[0]],
            ["elementID": "wall", "beatID": "beat-blue", "causeBeatID": "beat-blue", "before": defect == .discontinuity ? "green" : "red", "after": "blue", "excerpt": body[1]],
        ]
        let proposal: [String: Any] = ["mode": "abstract", "applicationReason": "The same wall has two explicitly related visual states, without inventing a narrative cause.",
            "beats": [["id": "beat-red", "sceneID": "red", "excerpt": body[0], "elementIDs": ["wall"]],
                      ["id": "beat-blue", "sceneID": "blue", "excerpt": body[1], "elementIDs": ["wall"]]],
            "edges": [], "temporalRelations": [["firstBeatID": "beat-red", "secondBeatID": "beat-blue",
                "kind": defect == .unknownOrder ? "unknown" : "before", "reason": "The red state must persist until the next wall change."]],
            "elements": [["id": "wall", "label": "Pale wall", "introductionBeatID": "beat-red", "payoffBeatIDs": [],
                "noPayoffReason": "The wall is visual context, not a planted narrative element."]],
            "stateChanges": stateChanges,
            "unresolvedDecisions": defect == .unresolvedDecision ? [["id": "wall-time", "affectedBeatIDs": ["beat-red", "beat-blue"],
                "question": "Which wall change happens first?", "alternatives": ["red before blue", "blue before red"]]] : [],
            "changeReview": ["reviewer": "Isolated deterministic acceptance response", "upstreamCause": "The user directed the wall-state revision.",
                "downstreamConsequence": "Script and all later approvals must remain pending until the state sequence is confirmed.",
                "affectedBeatIDs": ["beat-red", "beat-blue"], "checks": StoryCausalityDraftV1.ReviewQuestion.allCases.map {
                    ["question": $0.rawValue, "verdict": "satisfied", "explanation": "Both explicit wall changes and their stable identities remain in the draft."] }]]
        // The change lint refuses the agent's own unordered reuse of the wall, so that draft is the director's revision.
        let args: [String: Any] = ["origin": defect == .unknownOrder ? "user_revision" : "agent_revision", "summary_oneline": "The wall changes from dark through red to blue.",
            "body_markdown": body.joined(separator: "\n\n"), "causality_plan": proposal]
        return String(decoding: try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]), as: UTF8.self)
    }

}
