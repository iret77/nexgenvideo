import AppKit
import NexGenEngine

@MainActor
enum MusicvideoNativeAcceptance {
    struct GateEvidence: Codable {
        let phase: String
        let nextPhase: String
        let controlID: String
        let openControlID: String
        let surface: String
        let artifactTitle: String
        let openedFromPhase: String
        let artifactSHA256: String
        let approvalSHA256: String
        let lineageSHA256: String?
        let approvalState: String
        let gatesBeforeSHA256: String
        let gatesAfterSHA256: String
        let blockedReason: String
        let blockedBeforeApproval: Bool
        let readyBeforeClick: Bool
        let approvedPersisted: Bool
        let selectedPhaseAfter: String
        var handoffPhase: String
        var handoffHidden: Bool
        var packagedInstructions: Bool
        var handoffTurnID: String?
        var handoffInstructionsSHA256: String?
        let screenshots: [String]
    }

    private static var runtimes: [ObjectIdentifier: MusicvideoHostFlowAcceptance.RecordingRuntime] = [:]

    static func register(editor: EditorViewModel, runtime: MusicvideoHostFlowAcceptance.RecordingRuntime) {
        runtimes[ObjectIdentifier(editor)] = runtime
    }

    static func recordedPhases(for editor: EditorViewModel) throws -> [String] {
        guard let runtime = runtimes[ObjectIdentifier(editor)] else {
            throw FullflowAcceptanceFixture.Failure("The acceptance editor has no recording runtime.")
        }
        return runtime.phases
    }

    static func window(for editor: EditorViewModel) throws -> NSWindow {
        guard let window = NSApp.windows.first(where: {
            ($0.windowController as? EditorWindowController)?.editorViewModel === editor
        }) else { throw FullflowAcceptanceFixture.Failure("The native acceptance editor window is unavailable.") }
        return window
    }

    static func waitUntil(_ step: String = "native control or handoff", seconds: Double = 20, diagnostic: (() -> String)? = nil,
                          file: StaticString = #fileID, line: UInt = #line, _ ready: () throws -> Bool) async throws {
        let start = ContinuousClock.now, deadline = start.advanced(by: .seconds(seconds))
        defer {
            let elapsed = start.duration(to: .now)
            if elapsed >= .seconds(2) { FileHandle.standardError.write(Data("[acceptance-wait] \(elapsed) \(step) \(file):\(line)\n".utf8)) }
        }
        while ContinuousClock.now < deadline {
            if try ready() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw FullflowAcceptanceFixture.Failure("Native Musicvideo did not settle (\(step), \(file):\(line)): \(diagnostic?() ?? "no state available").")
    }

    static func click(_ identifier: String, in window: NSWindow, requiringEnabled: Bool = true) async throws {
        window.makeKeyAndOrderFront(nil)
        try await waitUntil("control \(identifier)", diagnostic: {
            "enabled=\(String(describing: WorkspaceUIAcceptance.probeState(identifier: identifier, in: window))), text=\(WorkspaceUIAcceptance.probeText(identifier: identifier, in: window) ?? "none")"
        }) {
            requiringEnabled ? WorkspaceUIAcceptance.probeState(identifier: identifier, in: window) == true
                : WorkspaceUIAcceptance.probeFrame(identifier: identifier, in: window) != nil
        }
        let revealed = await WorkspaceUIAcceptance.revealProbe(identifier, in: window)
        let visible = revealed && window.contentView.map {
            WorkspaceUIAcceptance.visibleProbe(identifier: identifier, in: window, containedBy: $0.bounds,
                requiredState: requiringEnabled ? true : nil)
        } == true
        let clickError = visible ? WorkspaceUIAcceptance.click(identifier: identifier, in: window) : "not sent"
        guard visible, clickError == nil else {
            throw FullflowAcceptanceFixture.Failure("The native control is not reachable: \(identifier) (revealed=\(revealed), "
                + "visible=\(visible), click=\(clickError ?? "none"), "
                + "enabled=\(String(describing: WorkspaceUIAcceptance.probeState(identifier: identifier, in: window))), "
                + "text=\(WorkspaceUIAcceptance.probeText(identifier: identifier, in: window) ?? "none")).")
        }
    }

    static func offersShow(_ approval: GateApproval, from other: String, editor: EditorViewModel, window: NSWindow) -> Bool {
        editor.workspaceFocus == .production && editor.shownProductionPhase == other && other != approval.phase
            && editor.agentService.pendingGateApproval?.id == approval.id
            && editor.agentService.gateBindingIsCurrent(approval)
            && WorkspaceUIAcceptance.probeState(identifier: "agent.gate.show-phase", in: window) == true
            && WorkspaceUIAcceptance.probeText(identifier: "agent.gate.show-phase", in: window) == approval.phaseLabel
            && ["agent.gate.approve", "agent.gate.changes", "agent.gate.decline"].allSatisfy {
                WorkspaceUIAcceptance.probeFrame(identifier: $0, in: window) == nil
            }
    }

    static func showsReview(_ approval: GateApproval, title: String, editor: EditorViewModel, window: NSWindow) -> Bool {
        editor.workspaceFocus == .production && editor.shownProductionPhase == approval.phase
            && editor.agentService.pendingGateApproval?.id == approval.id
            && editor.agentService.gateBindingIsCurrent(approval)
            && WorkspaceUIAcceptance.probeText(identifier: "production.artifact", in: window) == title
            && WorkspaceUIAcceptance.probeFrame(identifier: "agent.gate.show-phase", in: window) == nil
            && WorkspaceUIAcceptance.probeText(identifier: "agent.gate.decline", in: window) == "Later"
            && ["agent.gate.approve", "agent.gate.changes", "agent.gate.decline"].allSatisfy {
                WorkspaceUIAcceptance.probeState(identifier: $0, in: window) == true
            }
    }

    static func verifiedApproval(_ approval: GateApproval, persisted: Gates, root: URL,
                                 service: AgentService, priorMessages: Set<UUID>) throws -> GateArtifactFingerprint {
        let gate = persisted.get(approval.phase)
        let records = service.messages.filter { !priorMessages.contains($0.id) }
            .flatMap(\.hostStateRecords).filter { $0.state == .approved }
        guard service.pendingGateApproval == nil, service.gateApprovalError == nil,
              gate.approved, gate.state == .approved, gate.approvedBy == "user", gate.notes == approval.notes,
              let fingerprint = approval.artifactFingerprint, fingerprint.matches(dataRoot: root),
              fingerprint.phase == approval.phase, approval.phase == "project_init" || fingerprint.lineageSHA256 != nil,
              records.count == 1, records[0].phase == approval.phase, records[0].note == nil,
              records[0].currentSHA256 == fingerprint.sha256 else {
            throw FullflowAcceptanceFixture.Failure("The stored \(approval.phase) approval did not match the reviewed bytes, lineage and user decision.")
        }
        return fingerprint
    }

    static func approve(_ phase: String, editor: EditorViewModel, evidenceURL: URL,
                        awaitHandoff: Bool = true) async throws -> GateEvidence {
        let legacyOrder = ["project_init", "analysis", "brief", "production_design", "treatment", "storyboard",
            "bible", "shotlist", "sanity", "frames", "render"]
        guard let home = editor.workingRoot, let root = DataRootResolver.dataRoot(of: home),
              let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: root,
                expectedPack: editor.declaredPluginBinding, expectedProductionContract: editor.declaredProductionContract),
              workflow.packID == "musicvideo" else {
            throw FullflowAcceptanceFixture.Failure("Native approval requires its exact Music Video workflow.")
        }
        let order = workflow.isProductionV2
            ? ["project_init", "analysis", "brief", "production_design", "treatment", "script", "storyboard",
                "shot_planning", "bible", "shotlist", "sanity", "frames", "render_review", "render"] : legacyOrder
        guard editor.projectState?.phases.map(\.phase) == order else {
            throw FullflowAcceptanceFixture.Failure("The actual workflow differs from the independent native phase contract.")
        }
        let titles = ["script": "Script", "shot_planning": "Shot Planning", "render_review": "Render Review", "project_init": "Project", "analysis": "Analysis", "brief": "Project Brief",
            "production_design": "Production Design", "treatment": "Treatment", "storyboard": "Storyboard",
            "bible": "References", "shotlist": "Shot List", "sanity": "Review", "frames": "Review", "render": "Review"]
        guard let index = order.firstIndex(of: phase), let expectedTitle = titles[phase],
              let runtime = runtimes[ObjectIdentifier(editor)] else {
            throw FullflowAcceptanceFixture.Failure("Native approval requires the hermetic Musicvideo host runtime.")
        }
        let next = index + 1 < order.count ? order[index + 1] : "complete"
        let service = editor.agentService
        func waitFor(_ step: String, seconds: Double = 20, until ready: () throws -> Bool) async throws {
            try await waitUntil("\(phase): \(step)", seconds: seconds, diagnostic: {
                "phase=\(editor.projectState?.nextPhaseName ?? "none"), selected=\(editor.productionSelectedPhase ?? "none"), pending=\(service.pendingGateApproval?.phase ?? "none"), dialog=\(service.pendingDialog?.title ?? "none"), streaming=\(service.isStreaming), recorded=\(runtime.phases.joined(separator: ",")), error=\(service.gateApprovalError ?? service.streamError?.localizedDescription ?? "none"), running=\(editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) ?? "none"), reviewLoaded=\((try? Self.window(for: editor)).flatMap { WorkspaceUIAcceptance.probeText(identifier: "render-review.loaded", in: $0) } ?? "none")/\(editor.engineStateRevision)"
            }, ready)
        }
        // A refresh restarts the visible Render Review preparation, which holds a mutation lease.
        func hostSettled(_ window: NSWindow?) -> Bool {
            guard editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil else { return false }
            let review = "render-review.loaded"
            guard let window, WorkspaceUIAcceptance.probeFrame(identifier: review, in: window) != nil else { return true }
            return WorkspaceUIAcceptance.probeText(identifier: review, in: window) == String(editor.engineStateRevision)
                && WorkspaceUIAcceptance.probeState(identifier: review, in: window) == true
        }
        let editorWindow = try? Self.window(for: editor)
        // A running preparation or reanalysis passes over the whole song; size like the review-film build.
        let songSeconds = (try? PlanningWriterIO.read(PlaybackRangeV1.self, at: PlaybackRangeV1.currentPath, dataRoot: root))
            .map { $0.timebase.seconds(for: $0.audioDurationTicks) } ?? 0
        let hostJobSeconds = ProductionV2FilmAcceptance.ceiling(90, filmSeconds: songSeconds, perFilmSecond: 2)
        try await waitFor("agent idle") { !service.isStreaming }
        try await waitFor("host phase job finished", seconds: hostJobSeconds) { editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil }
        await editor.refreshEngineState()
        try await waitFor("host settled after refresh", seconds: hostJobSeconds) { hostSettled(editorWindow) }
        guard editor.projectState?.nextPhaseName == phase, let session = service.currentSessionId else {
            throw FullflowAcceptanceFixture.Failure("The native approval is not for the current phase: \(phase).")
        }
        let before = try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile))
        let gates = try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile)
        guard !gates.get(phase).approved else { throw FullflowAcceptanceFixture.Failure("The fixture tried to approve an already approved phase.") }
        let result = await ToolExecutor(editor: editor).execute(name: "approve_gate", args: ["phase": phase, "project_dir": root.path],
            origin: .inAppChat(sessionID: session), toolUseID: "native-gate-\(UUID().uuidString)")
        guard !result.isError else {
            let message = result.content.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined(separator: "\n")
            throw FullflowAcceptanceFixture.Failure("Native \(phase) approve_gate failed: \(message)")
        }
        guard let approval = service.pendingGateApproval, approval.phase == phase else {
            throw FullflowAcceptanceFixture.Failure("Native \(phase) approve_gate returned without its approval: pending=\(service.pendingGateApproval?.phase ?? "none").")
        }
        let window = try Self.window(for: editor)
        window.makeKeyAndOrderFront(nil)
        let controlID = "agent.gate.approve"
        let otherPhase = phase == "project_init" ? "brief" : "project_init"
        try await click("pipeline.overview.select.\(otherPhase)", in: window, requiringEnabled: false)
        try await waitFor("Show \(phase) only from \(otherPhase)") {
            offersShow(approval, from: otherPhase, editor: editor, window: window)
        }
        try await click("agent.gate.show-phase", in: window)
        try await waitFor("review \(expectedTitle)", seconds: hostJobSeconds) {
            showsReview(approval, title: expectedTitle, editor: editor, window: window) && hostSettled(window)
        }
        guard try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) == before,
              let host = window.contentView,
              WorkspaceUIAcceptance.visibleProbe(identifier: "production.artifact", in: window, containedBy: host.bounds) else {
            throw FullflowAcceptanceFixture.Failure("Show did not reveal the actual \(phase) artifact surface.")
        }
        let artifact = try currentArtifact(phase: phase, root: root, approval: approval)
        let original = try Data(contentsOf: artifact)
        let held = FileManager.default.temporaryDirectory.appendingPathComponent("gate-held-\(UUID().uuidString)")
        let scale = UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey)
        let scaleLabel = Int((scale > 0 ? scale : AppTheme.Typography.standardScale) * 100)
        let prefix = "scale-\(scaleLabel)-native-gate-\(phase)-\(UUID().uuidString)"
        func requireVisible(_ id: String, enabled: Bool) async throws {
            guard await WorkspaceUIAcceptance.revealProbe(id, in: window),
                  let dock = WorkspaceUIAcceptance.probeFrame(identifier: "production.dock", in: window),
                  host.bounds.contains(dock),
                  WorkspaceUIAcceptance.visibleProbe(identifier: id, in: window, containedBy: dock, requiredState: enabled) else {
                _ = try? capture(window, name: prefix + "-blocked-unreachable", evidenceURL: evidenceURL)
                throw FullflowAcceptanceFixture.Failure("The \(phase) control \(id) or its dock is clipped outside the visible workspace.")
            }
        }
        func exerciseDisabledApproval() async throws -> String {
            try await waitFor("disabled approval with a settled reason") {
                guard WorkspaceUIAcceptance.probeState(identifier: controlID, in: window) == false,
                      let reason = WorkspaceUIAcceptance.probeText(identifier: controlID, in: window) else { return false }
                return !reason.isEmpty && reason != GateApprovalControlState.checkingText
            }
            try await requireVisible(controlID, enabled: false)
            guard let reason = WorkspaceUIAcceptance.probeText(identifier: controlID, in: window),
                  WorkspaceUIAcceptance.click(identifier: controlID, in: window) == nil else {
                throw FullflowAcceptanceFixture.Failure("The disabled \(phase) approval could not receive the native test click.")
            }
            try await Task.sleep(for: .milliseconds(150))
            guard try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) == before,
                  service.pendingGateApproval?.id == approval.id, service.gateApprovalError == nil else {
                throw FullflowAcceptanceFixture.Failure("Clicking disabled \(phase) approval changed the gate.")
            }
            return reason
        }
        // Removing the bound document replaces Approve with Dismiss. Exercise the disabled click under the write lease first.
        let bound = phase != "project_init"
        if bound {
            let coordinator = editor.pipelinePhaseRunCoordinator
            guard let lease = coordinator.beginMutation(projectRoot: root, label: "Update \(approval.phaseLabel)") else {
                throw FullflowAcceptanceFixture.Failure("The \(phase) artifact is already being updated.")
            }
            defer { coordinator.endMutation(projectRoot: root, id: lease) }
            await editor.refreshEngineState()
            _ = try await exerciseDisabledApproval()
            try FileManager.default.moveItem(at: artifact, to: held)
        } else {
            try FileManager.default.moveItem(at: artifact, to: held)
        }
        var restored = false
        defer { if !restored { try? FileManager.default.moveItem(at: held, to: artifact) } }
        await editor.refreshEngineState()
        let reason: String
        if bound {
            try await waitFor("missing \(phase) invalidates the request", seconds: hostJobSeconds) {
                hostSettled(window) && !service.gateBindingIsCurrent(approval)
                    && WorkspaceUIAcceptance.probeText(identifier: "agent.gate.title", in: window) == "This request is out of date"
                    && WorkspaceUIAcceptance.probeState(identifier: "agent.gate.dismiss", in: window) == true
                    && ["agent.gate.approve", "agent.gate.changes", "agent.gate.decline", "agent.gate.show-phase"].allSatisfy {
                        WorkspaceUIAcceptance.probeFrame(identifier: $0, in: window) == nil
                    }
            }
            try await requireVisible("agent.gate.dismiss", enabled: true)
            reason = WorkspaceUIAcceptance.probeText(identifier: "agent.gate.title", in: window) ?? ""
        } else {
            reason = try await exerciseDisabledApproval()
        }
        let blocked = await NativeGateWriter.controlReadiness(projectDir: home, phase: phase,
            declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract, editor: editor,
            executionCoordinator: editor.pipelinePhaseRunCoordinator)
        guard !blocked.approval.isReady, blocked.activeOperation == nil, !reason.isEmpty,
              service.pendingGateApproval?.id == approval.id,
              try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) == before else {
            throw FullflowAcceptanceFixture.Failure("The missing \(phase) artifact did not block native approval.")
        }
        var screenshots = [try capture(window, name: prefix + "-blocked", evidenceURL: evidenceURL)]
        try FileManager.default.moveItem(at: held, to: artifact)
        restored = true
        guard try Data(contentsOf: artifact) == original else { throw FullflowAcceptanceFixture.Failure("The fixture did not restore exact artifact bytes.") }
        await editor.refreshEngineState()
        func controlEnabled() -> Bool { WorkspaceUIAcceptance.probeState(identifier: controlID, in: window) == true }
        func sharedVerdict() -> PhaseApprovalVerdict {
            editor.phaseApprovalReadiness.verdict(phase: approval.phase, rewind: approval.isRewind, editor: editor)
        }
        func readinessDiagnostic() -> String {
            let shared = editor.phaseApprovalReadiness
            return "shared=\(String(describing: sharedVerdict())), sharedPhase=\(shared.phase ?? "none"), "
                + "sharedRevision=\(shared.revision.map { String($0) } ?? "none"), revision=\(editor.engineStateRevision), "
                + "sharedRoot=\(shared.root?.path ?? "none"), root=\(editor.workingRoot?.path ?? "none"), "
                + "refreshing=\(shared.isRefreshing), running=\(editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) ?? "none")"
        }
        func restoredReadiness() async throws -> NativeGateControlReadiness {
            let deadline = Date().addingTimeInterval(hostJobSeconds)
            while Date() < deadline {
                if controlEnabled(), sharedVerdict() != .ready {
                    // One render pass lets a shared check that just restarted disable the control.
                    try await Task.sleep(for: .milliseconds(100))
                    if controlEnabled(), sharedVerdict() != .ready {
                        throw FullflowAcceptanceFixture.Failure("Restored \(phase) approval is enabled while the shared check is not ready: \(readinessDiagnostic()).")
                    }
                }
                if controlEnabled(), sharedVerdict() == .ready, hostSettled(window) {
                    let checked = editor.phaseApprovalReadiness.snapshot
                    let checkedRevision = editor.engineStateRevision
                    let fresh = await NativeGateWriter.controlReadiness(projectDir: home, phase: phase,
                        declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding,
                        declaredProductionContract: editor.declaredProductionContract, editor: editor,
                        executionCoordinator: editor.pipelinePhaseRunCoordinator)
                    if fresh.approval.isReady, controlEnabled(), sharedVerdict() == .ready { return fresh }
                    try await Task.sleep(for: .milliseconds(100))
                    if !fresh.approval.isReady, controlEnabled(), editor.engineStateRevision == checkedRevision,
                       editor.phaseApprovalReadiness.snapshot == checked {
                        throw FullflowAcceptanceFixture.Failure("Restored \(phase) approval is enabled while the authoritative check is blocked: "
                            + "blocker=\(fresh.approval.blocker ?? "none"), operation=\(fresh.activeOperation ?? "none"), \(readinessDiagnostic()).")
                    }
                }
                try await Task.sleep(for: .milliseconds(250))
            }
            throw FullflowAcceptanceFixture.Failure("Restored \(phase) approval did not become ready: "
                + "control=\(WorkspaceUIAcceptance.probeState(identifier: controlID, in: window).map(String.init(describing:)) ?? "missing"), "
                + "settled=\(hostSettled(window)), \(readinessDiagnostic()).")
        }
        let ready = try await restoredReadiness()
        guard showsReview(approval, title: expectedTitle, editor: editor, window: window) else {
            throw FullflowAcceptanceFixture.Failure("The original review did not return after restoring \(phase).")
        }
        try await requireVisible(controlID, enabled: true)
        screenshots.append(try capture(window, name: prefix + "-ready", evidenceURL: evidenceURL))
        let priorMessages = Set(service.messages.map(\.id))
        let turnCount = runtime.phases.count
        try await click(controlID, in: window)
        try await waitFor("approval persisted") { service.pendingGateApproval == nil || service.gateApprovalError != nil }
        guard service.gateApprovalError == nil else { throw FullflowAcceptanceFixture.Failure("Native gate commit failed: \(phase).") }
        await editor.refreshEngineState()
        if awaitHandoff {
            try await waitFor("handoff to \(next)") {
                if let error = service.streamError {
                    throw FullflowAcceptanceFixture.Failure("Native Musicvideo \(phase) handoff to \(next) failed: \(error.localizedDescription)")
                }
                return !service.isStreaming && runtime.phases.dropFirst(turnCount).contains(next)
            }
        } else {
            try await waitFor("Existing story intake") { service.pendingDialog?.title == "Existing story" }
        }
        let after = try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile))
        let persisted = try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile)
        let fingerprint = try verifiedApproval(approval, persisted: persisted, root: root, service: service, priorMessages: priorMessages)
        let selected = next == "complete" ? phase : next
        guard persisted.get(phase).approved, before != after, editor.productionSelectedPhase == selected,
              editor.projectState?.nextPhaseName == (next == "complete" ? nil : next),
              next != "complete" || editor.projectState?.isComplete == true else {
            throw FullflowAcceptanceFixture.Failure("The native \(phase) click did not persist and advance the visible phase.")
        }
        let hidden = service.messages.last(where: { $0.role == .user && !priorMessages.contains($0.id) }).map { $0.hidden && $0.userPresentation == nil } == true
        guard !awaitHandoff || hidden else { throw FullflowAcceptanceFixture.Failure("A host gate handoff appeared as a user turn.") }
        let handoffs = Array(runtime.handoffs.dropFirst(turnCount))
        let handoff = handoffs.last
        if awaitHandoff {
            guard handoffs.count == 1, handoff?.phase == next,
                  (handoff?.instructionsSHA256 != nil) == (next != "complete") else {
                throw FullflowAcceptanceFixture.Failure("The gate did not cause exactly one validated next-phase handoff.")
            }
        }
        if awaitHandoff, next != "complete" {
            let continueID = "pipeline.overview.dock.continue"
            let nextApprovalID = "pipeline.overview.approve.\(next)"
            let reasonID = "pipeline.overview.dock.reason"
            try await waitUntil("\(phase): settled \(next) phase controls", seconds: hostJobSeconds, diagnostic: {
                "reason=\(WorkspaceUIAcceptance.probeText(identifier: reasonID, in: window) ?? "missing"), continue=\(String(describing: WorkspaceUIAcceptance.probeState(identifier: continueID, in: window))), approve=\(String(describing: WorkspaceUIAcceptance.probeState(identifier: nextApprovalID, in: window))), streaming=\(service.isStreaming), dialog=\(service.pendingDialog?.title ?? "none")"
            }) {
                host.layoutSubtreeIfNeeded()
                guard editor.productionSelectedPhase == next,
                      let message = WorkspaceUIAcceptance.probeText(identifier: reasonID, in: window),
                      !message.isEmpty else {
                    return false
                }
                guard !message.hasPrefix(PhaseControlReadiness.failurePrefix) else {
                    throw FullflowAcceptanceFixture.Failure("\(phase): the healthy \(PhaseDisplay.label(next)) phase reported a phase-control failure: \(message)")
                }
                guard message != PhaseControlReadiness.checking.dockMessage, !message.hasPrefix("Wait for ") else { return false }
                if WorkspaceUIAcceptance.probeState(identifier: continueID, in: window) == true {
                    let action = WorkspaceUIAcceptance.probeText(identifier: continueID, in: window)
                    return action == "Start" || action == "Continue"
                }
                return WorkspaceUIAcceptance.probeState(identifier: nextApprovalID, in: window) == true
            }
        }
        screenshots.append(try capture(window, name: prefix + "-approved", evidenceURL: evidenceURL))
        return GateEvidence(phase: phase, nextPhase: next, controlID: controlID, openControlID: "agent.gate.show-phase",
            surface: editor.workspaceFocus.rawValue, artifactTitle: expectedTitle, openedFromPhase: otherPhase,
            artifactSHA256: FileDigest.sha256(of: original), approvalSHA256: fingerprint.sha256,
            lineageSHA256: fingerprint.lineageSHA256, approvalState: persisted.get(phase).state.rawValue,
            gatesBeforeSHA256: FileDigest.sha256(of: before), gatesAfterSHA256: FileDigest.sha256(of: after),
            blockedReason: reason, blockedBeforeApproval: !blocked.approval.isReady, readyBeforeClick: ready.approval.isReady,
            approvedPersisted: persisted.get(phase).approved, selectedPhaseAfter: editor.productionSelectedPhase ?? "missing",
            handoffPhase: handoff?.phase ?? "intake", handoffHidden: awaitHandoff && hidden,
            packagedInstructions: handoff?.instructionsSHA256 != nil, handoffTurnID: handoff?.turnID,
            handoffInstructionsSHA256: handoff?.instructionsSHA256, screenshots: screenshots)
    }

    private static func currentArtifact(phase: String, root: URL, approval: GateApproval) throws -> URL {
        guard let fingerprint = approval.artifactFingerprint, fingerprint.matches(dataRoot: root) else {
            throw FullflowAcceptanceFixture.Failure("The current phase has no bound artifact: \(phase).")
        }
        if phase == "project_init" {
            guard fingerprint.path == PipelineLayout.projectFile, let song = AudioProjectLayout.songFiles(dataRoot: root).first else {
                throw FullflowAcceptanceFixture.Failure("Project Init requires its actual project file and assigned song.")
            }
            return song
        }
        return try ProjectLocalFile.resolve(fingerprint.path, dataRoot: root)
    }

    private static func capture(_ window: NSWindow, name: String, evidenceURL: URL) throws -> String {
        guard let view = window.contentView else { throw FullflowAcceptanceFixture.Failure("The native host is unavailable.") }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw FullflowAcceptanceFixture.Failure("The native gate could not be captured.") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw FullflowAcceptanceFixture.Failure("The native gate capture is empty.") }
        let filename = name + ".png"
        try data.write(to: evidenceURL.appendingPathComponent(filename), options: .atomic)
        return filename
    }
}
