import Foundation
import Testing
@testable import NexGenVideo
import NexGenEngine

/// Covers durable user-gate requests and host-owned decisions.
@MainActor
@Suite("Gate approval — the user's decision (HAX G11)")
struct GateApprovalTests {

    // MARK: - Pure model

    @Test("GateApproval carries the human phase label, not the raw id")
    func carriesHumanPhaseLabel() {
        let approval = GateApproval(phase: "brief", notes: "looks good", declaredProductionContract: nil)
        #expect(approval.phase == "brief")
        #expect(approval.phaseLabel == PhaseDisplay.label("brief"))
        #expect(approval.phaseLabel == "Brief")
        #expect(approval.notes == "looks good")
        #expect(approval.sourceToolName == ToolName.approveGate.rawValue)

        // A snake_case id resolves to its curated title, never leaking the raw key to the card.
        #expect(GateApproval(phase: "production_design", declaredProductionContract: nil).phaseLabel == "Production Design")
    }

    @Test("gate approvals preserve the requesting tool for diagnostics")
    func preservesSourceTool() {
        let approval = GateApproval(
            phase: "brief", declaredProductionContract: nil,
            sourceToolName: ToolName.setGateState.rawValue
        )

        #expect(approval.scoped(to: UUID()).sourceToolName == ToolName.setGateState.rawValue)
        #expect(!approval.matchesRequest(GateApproval(phase: "brief", declaredProductionContract: nil)))
    }

    @Test("Only the approving states surface a user confirmation")
    func onlyApprovingStatesNeedConfirmation() {
        #expect(GateApproval.isApproval(.approved))
        #expect(GateApproval.isApproval(.approvedWithNotes))
        #expect(GateApproval.isApproval(.needsRevision) == false)
        #expect(GateApproval.isApproval(.pending) == false)
    }

    @Test("Reopen names both actions and only the approvals the host will actually reset")
    func reopenSummary() throws {
        let request = try PhaseReopenRequest(change: "Show the street from the doorway.",
                                             reason: "The audience needs to see where the singer is going.")
        let approval = GateApproval(phase: "storyboard", reopen: request,
            action: .rewind(gatesSHA256: "unchanged", phases: ["storyboard", "shot_planning"]),
            declaredProductionContract: nil)
        let text = try #require(approval.scoped(to: UUID()).reopenSummary)
        #expect(text.contains("Show the street from the doorway."))
        #expect(text.contains("The audience needs to see where the singer is going."))
        #expect(text.contains("Choose Reopen"))
        #expect(text.contains("approve Storyboard, Shot Planning again"))
        #expect(text.contains("Nothing generated is lost."))
        #expect(text.contains("Keep Storyboard to leave all approvals in place"))
    }

    @Test("Reopen refuses internal identifiers in either field")
    func reopenRejectsInternalTerms() {
        for token in ["location_view_request", "wide.dawn", "beats b1-b9", "step-12", "storyboard v1",
                      "storyboard/current.yaml", "scene03", "version 2", "  ", "Redo frame-03", "Move setup-2 closer", "side-door-2 view",
                      "Add the locationViewRequest", String(repeating: "a", count: 101)] {
            #expect(throws: ToolError.self) { try PhaseReopenRequest(change: token, reason: "The entrance is hidden.") }
            #expect(throws: ToolError.self) { try PhaseReopenRequest(change: "Show the entrance.", reason: token) }
        }
        for plain in ["Use a well-lit close-up on her iPhone.", "The 35-mm look and the front-door light stay."] {
            #expect(throws: Never.self) { try PhaseReopenRequest(change: plain, reason: plain, viewIDs: ["stage-left"]) }
        }
        #expect(throws: ToolError.self) {
            try PhaseReopenRequest(change: "Add the stage-left.", reason: "The entrance is hidden.", viewIDs: ["stage-left"])
        }
        #expect(throws: ToolError.self) {
            try PhaseReopenRequest(change: "Show the entrance.", reason: "The stage-left is missing.", viewIDs: ["stage-left"])
        }
    }

    // MARK: - Request / resolve seam

    @Test("requestGateApproval returns immediately and leaves one durable card")
    func requestReturnsPending() throws {
        let editor = EditorViewModel()
        let service = editor.agentService

        let request = try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil))
        #expect(request.isNew)
        #expect(service.pendingGateApproval?.phase == "brief")
    }

    @Test("A retry preserves the original card and request id")
    func retryIsIdempotent() throws {
        let editor = EditorViewModel()
        let service = editor.agentService

        let first = try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil))
        let retry = try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil))

        #expect(retry.isNew == false)
        #expect(retry.matchesRequestedApproval)
        #expect(retry.approval.id == first.approval.id)
        #expect(service.pendingGateApproval?.id == first.approval.id)
    }

    @Test("A competing request cannot replace the open card")
    func competingRequestKeepsFirstCard() throws {
        let editor = EditorViewModel()
        let service = editor.agentService

        let first = try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil))
        let competing = try service.requestGateApproval(GateApproval(phase: "analysis", declaredProductionContract: nil))

        #expect(competing.isNew == false)
        #expect(competing.matchesRequestedApproval == false)
        #expect(competing.approval.id == first.approval.id)
        #expect(service.pendingGateApproval?.phase == "brief")

        let dialog = AgentDialog(
            id: "blocked-dialog",
            title: "Choose",
            symbol: "questionmark",
            intro: nil,
            costHint: nil,
            confirmLabel: "Continue",
            textField: nil,
            sections: []
        )
        #expect(throws: ToolError.self) {
            try service.presentDialog(dialog)
        }
        #expect(service.pendingDialog == nil)
        #expect(service.pendingGateApproval?.id == first.approval.id)
    }

    @Test("A dialog prevents a gate card from being added")
    func dialogBlocksGateRequest() throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        let dialog = AgentDialog(
            id: "existing-dialog",
            title: "Choose",
            symbol: "questionmark",
            intro: nil,
            costHint: nil,
            confirmLabel: "Continue",
            textField: nil,
            sections: []
        )
        try service.presentDialog(dialog)

        #expect(throws: ToolError.self) {
            try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil))
        }
        #expect(service.pendingGateApproval == nil)
        #expect(service.pendingDialog?.id == dialog.id)
    }

    @Test("A native gate mutation and composer decisions exclude each other")
    func nativeGateMutationOwnsDecisionBoundary() async throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        let mutationID = try #require(service.beginNativeGateMutation())

        #expect(throws: ToolError.self) {
            try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil))
        }
        let option = SpendOption(
            modelId: "model",
            modelName: "Model",
            target: ResolvedGenerationTarget(
                modelId: "model",
                provider: .fal,
                endpoint: "model",
                binding: nil
            ),
            requiresCatalogAvailability: false
        )
        let spend = SpendApproval(
            id: "spend",
            recommendedOptionId: option.id,
            options: [option],
            actionLabel: "Generate image"
        )
        #expect(throws: ToolError.self) {
            try service.requestSpendApproval(
                spend,
                origin: .direct,
                editor: editor,
                execute: { _, _ in .ok("unexpected") }
            )
        }

        service.endNativeGateMutation(mutationID)
        #expect(try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil)).isNew)
        #expect(service.beginNativeGateMutation() == nil)
    }

    @Test("Cancelling the model transport does not decide or remove the gate")
    func transportCancellationKeepsCard() throws {
        let editor = EditorViewModel()
        let service = editor.agentService

        _ = try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil))
        service.cancel()

        #expect(service.pendingGateApproval?.phase == "brief")
    }

    @Test("Declining is an explicit decision and clears the card")
    func declineClears() async throws {
        let editor = EditorViewModel()
        let service = editor.agentService

        _ = try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil))
        let result = await service.resolveGate(.declined, approvalID: service.pendingGateApproval?.id ?? "missing")

        #expect(result?.isError == false)
        #expect(service.pendingGateApproval == nil)
    }

    @Test("A delayed decision cannot resolve a replacement approval", arguments: [GateDecision.approved, .declined])
    func delayedDecisionKeepsReplacement(decision: GateDecision) async throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        let original = try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil)).approval
        _ = await service.resolveGate(.declined, approvalID: original.id)
        let replacement = try service.requestGateApproval(GateApproval(phase: "analysis", declaredProductionContract: nil)).approval
        let result = await service.resolveGate(decision, approvalID: original.id)
        #expect(result == nil)
        #expect(service.pendingGateApproval?.id == replacement.id)
        #expect(service.gateApprovalError == nil)
        #expect(!service.gateApprovalIsWriting)
    }

    @Test("Later releases the composer without queuing an embedded turn")
    func embeddedGateKeepsResumeOwner() async throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        service.newChat()
        service.isStreaming = true
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: try #require(service.currentSessionId),
            runtimeGenerationID: UUID()
        )

        _ = try service.requestGateApproval(
            GateApproval(phase: "brief", declaredProductionContract: nil),
            origin: origin
        )
        _ = await service.resolveGate(.declined, approvalID: service.pendingGateApproval?.id ?? "missing")

        #expect(service.pendingGateApproval == nil)
        #expect(!service.hasPendingHostFollowUp)
        #expect(!service.isComposerBlocked)

        service.isStreaming = false
        #expect(!service.resumePendingGateFollowUp())
        #expect(!service.hasPendingHostFollowUp)
    }

    @Test("An external MCP approval does not start an unrelated in-app turn")
    func externalApprovalDoesNotSendInAppMessage() async throws {
        let editor = EditorViewModel()
        let service = editor.agentService

        _ = try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil))
        _ = await service.resolveGate(.declined, approvalID: service.pendingGateApproval?.id ?? "missing")
        await Task.yield()

        #expect(!service.messages.contains { $0.role == .user })
        #expect(service.messages.flatMap(\.hostStateRecords).last?.state == .declined)
        #expect(service.streamError?.errorDescription == nil)
    }

    @Test("caller origin, never global streaming state, owns gate resumption")
    func explicitCallerOriginOwnsResumption() async throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        service.newChat()
        service.isStreaming = true
        let unrelatedChat = try #require(service.currentSessionId)
        let externalSession = UUID()

        _ = try service.requestGateApproval(
            GateApproval(phase: "brief", declaredProductionContract: nil),
            origin: .externalMCP(sessionID: externalSession)
        )
        #expect(service.pendingGateApproval?.sessionId == nil)
        _ = await service.resolveGate(.declined, approvalID: service.pendingGateApproval?.id ?? "missing")
        #expect(!service.messages.contains { $0.role == .user })

        _ = try service.requestGateApproval(
            GateApproval(phase: "brief", declaredProductionContract: nil),
            origin: .embeddedRuntime(
                chatSessionID: unrelatedChat,
                runtimeGenerationID: UUID()
            )
        )
        #expect(service.pendingGateApproval?.sessionId == unrelatedChat)
    }

    @Test("an unknown embedded chat header is treated as external MCP")
    func unknownEmbeddedChatCannotClaimResumption() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }

        let result = await h.executor.execute(
            name: "approve_gate",
            args: ["project_dir": dataRoot.path, "phase": "project_init"],
            origin: .embeddedRuntime(
                chatSessionID: UUID(),
                runtimeGenerationID: UUID()
            )
        )

        #expect(result.turnDisposition == .suspendTurn)
        #expect(h.editor.agentService.pendingGateApproval?.sessionId == nil)
    }

    @Test("approve_gate returns approval_pending without waiting or writing")
    func toolReturnsPending() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }

        let result = await h.runRaw(
            "approve_gate",
            args: ["project_dir": dataRoot.path, "phase": "project_init"]
        )
        let payload = try JSONSerialization.jsonObject(
            with: Data(ToolHarness.textOf(result).utf8)
        ) as? [String: Any]

        #expect(result.isError == false)
        #expect(result.turnDisposition == .suspendTurn)
        #expect(payload?["status"] as? String == "approval_pending")
        let approvalSurface = try #require(payload?["approval_surface"] as? String)
        #expect(approvalSurface.hasPrefix(EditorViewModel.WorkspaceFocus.production.label))
        #expect(approvalSurface.contains("below the current phase"))
        #expect(!approvalSurface.contains("Tasks"))
        #expect(payload?["review_surface"] as? String
            == "\(EditorViewModel.WorkspaceFocus.production.label) · \(PhaseDisplay.label("project_init"))")
        #expect(h.editor.agentService.pendingGateApproval?.phase == "project_init")

        let state = try await h.runOK("get_project_state", args: ["project_dir": dataRoot.path]) as? [String: Any]
        let phases = try #require(state?["phases"] as? [[String: Any]])
        #expect(phases.first { $0["phase"] as? String == "project_init" }?["state"] as? String == "pending")
    }

    @Test("a pending gate records checked without recording approval")
    func pendingGateRecordsCheckedState() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        h.editor.agentService.newChat()
        let sessionID = try #require(h.editor.agentService.currentSessionId)
        h.editor.agentService.messages = [AgentMessage(
            role: .assistant,
            blocks: [.toolUse(id: "gate", name: "approve_gate", inputJSON: "{}")]
        )]

        let result = await h.executor.execute(
            name: "approve_gate",
            args: ["project_dir": dataRoot.path, "phase": "project_init"],
            origin: .inAppChat(sessionID: sessionID),
            toolUseID: "gate"
        )

        #expect(!result.isError)
        #expect(result.turnDisposition == .suspendTurn)
        let state = h.editor.agentService.messages.flatMap(\.hostStateRecords).last
        #expect(state?.state == .checked)
        #expect(state?.state != .approved)
        #expect(h.editor.agentService.pendingGateApproval?.phase == "project_init")
    }

    @Test("set_gate_state approval request does not mark the project edited")
    func setStateApprovalRequestDoesNotDirty() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        var dirtied = 0
        h.editor.onPipelineChanged = { dirtied += 1 }

        let result = await h.runRaw("set_gate_state", args: [
            "project_dir": dataRoot.path,
            "phase": "project_init",
            "state": "approved",
        ])
        let payload = try JSONSerialization.jsonObject(
            with: Data(ToolHarness.textOf(result).utf8)
        ) as? [String: Any]

        #expect(payload?["status"] as? String == "approval_pending")
        #expect(dirtied == 0)
    }

    @Test("set_gate_state immediate write marks the project edited once")
    func setStateImmediateWriteDirtiesOnce() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        var dirtied = 0
        h.editor.onPipelineChanged = { dirtied += 1 }

        let result = await h.runRaw("set_gate_state", args: [
            "project_dir": dataRoot.path,
            "phase": "project_init",
            "state": "needs_revision",
        ])

        #expect(result.isError == false)
        #expect(dirtied == 1)
    }

    @Test("set_gate_state cannot mark an unreached phase for revision")
    func setStateRejectsFuturePhase() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }

        let result = await h.runRaw("set_gate_state", args: [
            "project_dir": dataRoot.path,
            "phase": "brief",
            "state": "needs_revision",
        ])

        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("future phase"))
    }

    @Test("a missing project keeps approval open for reopen recovery")
    func missingProjectKeepsApprovalOpen() async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        let home = FrameInventory.projectHome(of: savedRoot)
        try Fixtures.prepareProjectPackage(at: home)
        h.editor.projectURL = home
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let service = h.editor.agentService
        let liveRoot = try #require(h.editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        let request = try service.requestGateApproval(GateApproval(
            phase: "project_init",
            dataRoot: liveRoot,
            declaredProductionContract: .current
        ))
        try FileManager.default.removeItem(at: liveRoot)
        let review = GateReviewModel()
        #expect(review.isChecking)
        await review.refresh(approval: request.approval, editor: h.editor)
        #expect(!review.isChecking)
        #expect(!review.isReady)
        #expect(review.readyApprovalID == nil)
        #expect(review.blocker != nil)
        let result = await service.resolveGate(.approved, approvalID: service.pendingGateApproval?.id ?? "missing")

        #expect(result?.isError == true)
        #expect(service.pendingGateApproval?.id == request.approval.id)
        #expect(service.pendingGateApproval?.phase == "project_init")
        #expect(service.gateApprovalError?.contains("Reopen") == true)
    }

    @Test("a competing approval never records checked for the requested phase")
    func competingApprovalDoesNotRecordChecked() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let service = h.editor.agentService
        service.newChat()
        let sessionID = try #require(service.currentSessionId)
        let origin = ToolCallOrigin.inAppChat(sessionID: sessionID)
        service.messages = [AgentMessage(
            role: .assistant,
            blocks: [.toolUse(id: "competing", name: "approve_gate", inputJSON: "{}")]
        )]
        _ = try service.requestGateApproval(
            GateApproval(phase: "brief", declaredProductionContract: nil),
            origin: origin
        )

        let result = await h.executor.execute(
            name: "approve_gate",
            args: ["project_dir": dataRoot.path, "phase": "project_init"],
            origin: origin,
            toolUseID: "competing"
        )

        #expect(!result.isError)
        #expect(result.turnDisposition == .suspendTurn)
        #expect(service.pendingGateApproval?.phase == "brief")
        #expect(service.messages.flatMap(\.hostStateRecords).isEmpty)
    }

    @Test("gate structure failure is agent correction, not wait-and-retry")
    func gateStructureFailureIsAgentCorrection() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let service = h.editor.agentService
        service.newChat()
        let sessionID = try #require(service.currentSessionId)
        service.messages = [AgentMessage(
            role: .assistant,
            blocks: [.toolUse(id: "gate", name: "approve_gate", inputJSON: "{}")]
        )]
        let pending = await h.executor.execute(
            name: "approve_gate",
            args: ["project_dir": dataRoot.path, "phase": "project_init"],
            origin: .inAppChat(sessionID: sessionID),
            toolUseID: "gate"
        )
        #expect(!pending.isError)
        let target = try #require(service.pendingGateApproval?.artifactFingerprint)
        try FileManager.default.removeItem(
            at: PipelineLayout.url(PipelineLayout.gatesFile, in: dataRoot)
        )

        let result = await service.resolveGate(.approved, approvalID: service.pendingGateApproval?.id ?? "missing")

        #expect(result?.isError == true)
        #expect(service.pendingGateApproval == nil)
        let state = try #require(service.messages.flatMap(\.hostStateRecords).last)
        #expect(state.state == .approvalFailed)
        #expect(state.action == .agentCorrection)
        #expect(state.artifactPath == target.path && state.currentSHA256 == target.sha256)
    }

    @Test("An approved gate cannot resume the agent across a host-owned intake card")
    func approvalDefersFollowUpUntilIntakeCompletes() async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        let home = FrameInventory.projectHome(of: savedRoot)
        try Fixtures.prepareProjectPackage(at: home)
        h.editor.projectURL = home
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dataRoot = try #require(h.editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        let service = h.editor.agentService
        service.newChat()
        service.isStreaming = true
        _ = try service.requestGateApproval(GateApproval(
            phase: "project_init",
            dataRoot: dataRoot,
            declaredProductionContract: .current
        ), origin: .inAppChat(sessionID: try #require(service.currentSessionId)))
        service.isStreaming = false

        let intake = AgentDialog(
            id: "hardstep.brief.script",
            title: "Existing story",
            symbol: "doc.text",
            intro: nil,
            costHint: nil,
            confirmLabel: "Continue",
            textField: nil,
            sections: [],
            fileIntake: AgentDialog.FileIntake(
                accept: ["text"],
                prompt: nil,
                allowsMultiple: false,
                attachAs: "script",
                namePrompt: nil,
                required: false
            ),
            purpose: .workflowIntake
        )
        let result = await service.resolveGate(.approved, approvalID: service.pendingGateApproval?.id ?? "missing")
        #expect(result?.isError == false)
        try service.presentDialog(intake)
        #expect(!service.resumePendingGateFollowUp())
        await Task.yield()
        #expect(service.pendingDialog?.id == intake.id)

        service.abandonDialog()
        #expect(!service.resumePendingGateFollowUp())
        #expect(service.hasPendingHostFollowUp)
    }

    @Test("The held Brief handoff asks for the story material until the user picks either way", arguments: [nil, "A lighthouse keeper leaves."] as [String?])
    func heldHandoffAsksForStoryChoice(pastedStory: String?) async throws {
        let (h, savedRoot, cleanup) = try scaffold()
        let home = FrameInventory.projectHome(of: savedRoot)
        try Fixtures.prepareProjectPackage(at: home)
        h.editor.projectURL = home
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dataRoot = try #require(h.editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        let service = h.editor.agentService
        service.newChat()
        let sessionID = try #require(service.currentSessionId)
        service.messages = [AgentMessage(role: .assistant, blocks: [.text("Project setup is ready.")])]
        service.isStreaming = true
        _ = try service.requestGateApproval(GateApproval(
            phase: "project_init",
            dataRoot: dataRoot,
            declaredProductionContract: .current
        ), origin: .inAppChat(sessionID: sessionID))
        service.isStreaming = false
        let result = await service.resolveGate(.approved, approvalID: service.pendingGateApproval?.id ?? "missing")
        #expect(result?.isError == false)
        await h.editor.refreshEngineState()

        #expect(h.editor.projectState?.nextPhaseName == "brief")
        #expect(service.hasPendingHostFollowUp)
        #expect(service.composerBlocker == .storyChoice)
        #expect(AgentSurfaceState.resolve(.current(editor: h.editor)).dockOwner == .storyChoice)

        service.newChat()
        #expect(!service.awaitsStoryChoice)
        service.selectSession(sessionID)
        #expect(service.awaitsStoryChoice)

        if let pastedStory {
            try PipelineStorySourceWriter.confirmPastedSource(text: pastedStory, editor: h.editor)
        } else {
            try PipelineStorySourceWriter.confirmGreenfield(editor: h.editor)
        }
        #expect(!service.awaitsStoryChoice)
        #expect(service.composerBlocker != .storyChoice)
    }

    @Test("a gate decision suspends the tool batch before later calls execute")
    func gateSuspendsRemainingToolBatch() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let service = h.editor.agentService
        service.newChat()
        let sessionID = try #require(service.currentSessionId)
        let assistant = AgentMessage(
            role: .assistant,
            blocks: [
                .toolUse(
                    id: "gate",
                    name: "approve_gate",
                    inputJSON: "{\"project_dir\":\"\(dataRoot.path)\",\"phase\":\"project_init\"}"
                ),
                .toolUse(id: "later", name: "get_timeline", inputJSON: "{}"),
            ]
        )
        service.messages = [assistant]

        let suspended = await service.runPendingToolUses(
            assistantID: assistant.id,
            origin: .inAppChat(sessionID: sessionID)
        )

        #expect(suspended)
        let results = try #require(service.messages.last?.blocks)
        #expect(results.count == 2)
        guard case .toolResult(_, _, let gateError) = results[0],
              case .toolResult(_, let laterContent, let laterError) = results[1]
        else {
            Issue.record("Expected one gate result and one skipped result")
            return
        }
        #expect(!gateError)
        #expect(laterError)
        #expect(laterContent.contains { block in
            if case .text(let text) = block {
                return text.contains("Not executed")
            }
            return false
        })
    }

    @Test("fast external resolution keeps the old logical MCP turn fenced")
    func fastExternalResolutionKeepsTurnFenced() async throws {
        let h = ToolHarness()
        let origin = ToolCallOrigin.externalMCP(sessionID: UUID())

        _ = try h.editor.agentService.requestGateApproval(
            GateApproval(phase: "brief", declaredProductionContract: nil),
            origin: origin
        )
        _ = await h.editor.agentService.resolveGate(.declined, approvalID: h.editor.agentService.pendingGateApproval?.id ?? "missing")

        let stale = await h.executor.execute(
            name: "get_timeline",
            args: [:],
            origin: origin
        )
        #expect(stale.isError)
        #expect(ToolHarness.textOf(stale).contains("logical agent turn is suspended"))

        let reinitialized = await h.executor.execute(
            name: "get_timeline",
            args: [:],
            origin: .externalMCP(sessionID: UUID())
        )
        #expect(!reinitialized.isError)
    }

    @Test("an embedded follow-up cannot revive its superseded MCP turn")
    func embeddedFollowUpKeepsOldMCPSessionFenced() async throws {
        let h = ToolHarness()
        h.editor.agentService.newChat()
        let chatID = try #require(h.editor.agentService.currentSessionId)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: chatID,
            runtimeGenerationID: UUID()
        )

        _ = try h.editor.agentService.requestGateApproval(
            GateApproval(phase: "brief", declaredProductionContract: nil),
            origin: origin
        )
        _ = await h.editor.agentService.resolveGate(.declined, approvalID: h.editor.agentService.pendingGateApproval?.id ?? "missing")
        #expect(!h.editor.agentService.resumePendingGateFollowUp())
        #expect(!h.editor.agentService.hasPendingHostFollowUp)

        let stale = await h.executor.execute(
            name: "get_timeline",
            args: [:],
            origin: origin
        )
        #expect(stale.isError)

        let replacement = await h.executor.execute(
            name: "get_timeline",
            args: [:],
            origin: .embeddedRuntime(
                chatSessionID: chatID,
                runtimeGenerationID: UUID()
            )
        )
        #expect(!replacement.isError)
    }

    @Test("Deleting a chat clears its gate follow-up and resumes its tool origin")
    func deletingChatClearsGateFollowUp() async throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        service.newChat()
        service.isStreaming = true
        let chatID = try #require(service.currentSessionId)
        let origin = ToolCallOrigin.inAppChat(sessionID: chatID)

        _ = try service.requestGateApproval(
            GateApproval(phase: "brief", declaredProductionContract: nil),
            origin: origin
        )
        _ = await service.resolveGate(.declined, approvalID: service.pendingGateApproval?.id ?? "missing")
        #expect(service.toolCallBlockReason(
            tool: .getTimeline,
            args: [:],
            origin: origin
        ) != nil)

        service.deleteSession(chatID)

        #expect(!service.hasPendingHostFollowUp)
        #expect(service.toolCallBlockReason(
            tool: .getTimeline,
            args: [:],
            origin: origin
        ) == nil)
    }

    @Test("Reconnected revision requests reuse the pending host decision")
    func revisionRetryIsIdempotent() throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        let origin = ToolCallOrigin.externalMCP(sessionID: UUID())
        let approval = GateApproval(phase: "storyboard", reopen: try PhaseReopenRequest(change: "Widen the opening shot.", reason: "The doorway is out of frame."),
            action: .rewind(gatesSHA256: "unchanged", phases: ["storyboard", "bible"]),
            declaredProductionContract: nil,
            sourceToolName: ToolName.rewind.rawValue)
        let first = try service.requestGateApproval(approval, origin: origin)
        #expect(service.toolCallBlockReason(tool: .rewind,
            args: ["target_phase": "storyboard"], origin: origin) == nil)
        let retry = try service.requestGateApproval(approval, origin: origin)
        #expect(!retry.isNew)
        #expect(first.approval.id == retry.approval.id)
        #expect(service.toolCallBlockReason(tool: .writeShotlist, args: [:], origin: origin) != nil)
    }

    @Test("External repair recovery stays visible and unblocks only its own origin")
    func externalRepairRecovery() {
        let editor = EditorViewModel()
        let service = editor.agentService
        service.newChat()
        let origin = ToolCallOrigin.externalMCP(sessionID: UUID())
        let other = ToolCallOrigin.externalMCP(sessionID: UUID())
        service.pausePipelineRepair(tool: "write_shotlist", detail: "invalid input", origin: origin)
        #expect(service.currentPipelineRepairFailure != nil)
        #expect(service.toolCallBlockReason(tool: .getProjectState, args: [:], origin: origin) != nil)
        service.clearPipelineRepair(origin: other)
        #expect(service.currentPipelineRepairFailure != nil)
        service.retryPipelineRepair()
        #expect(service.currentPipelineRepairFailure == nil)
        #expect(service.toolCallBlockReason(tool: .getProjectState, args: [:], origin: origin) == nil)
        #expect(!service.hasPendingHostFollowUp)
    }

    @Test("root-bound approvals reject unopened, foreign, or differently declared projects",
          arguments: ["unopened", "foreign-root", "different-workflow"])
    func rootedApprovalRequiresMatchingOpenedProject(scope: String) throws {
        let (h, savedRoot, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        var root = savedRoot
        if scope != "unopened" { root = try h.openProject(dataRoot: savedRoot) }
        var requestedRoot = root
        if scope == "foreign-root" {
            requestedRoot = try ProjectScaffold.initProject(
                home: cleanup.appendingPathComponent("other", isDirectory: true), name: "other", mode: .beat)
        }
        let gatesURL = PipelineLayout.url(PipelineLayout.gatesFile, in: requestedRoot)
        let before = try Data(contentsOf: gatesURL)
        #expect(h.editor.declaredProductionContract == (scope == "unopened" ? nil : .current))

        #expect(throws: ToolError.self) {
            try h.editor.agentService.requestGateApproval(GateApproval(
                phase: "project_init", dataRoot: requestedRoot,
                declaredProductionContract: scope == "different-workflow" ? nil : .current))
        }

        #expect(h.editor.agentService.pendingGateApproval == nil)
        #expect(try Data(contentsOf: gatesURL) == before)
    }

    @Test("External changes preserve the exact note, return once to the request owner, and never approve")
    func externalChangesReturnOnce() async throws {
        let (h, root, cleanup) = try scaffold(openProject: true)
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        let service = h.editor.agentService
        let origin = ToolCallOrigin.externalMCP(sessionID: UUID())
        let before = try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile))
        let result = await h.executor.execute(name: "approve_gate", args: ["project_dir": root.path, "phase": "project_init"], origin: origin)
        #expect(!result.isError)
        let approval = try #require(service.pendingGateApproval)
        #expect(service.toolCallBlockReason(tool: .getProjectState, args: [:], origin: origin) == nil)
        let note = "  Keep the project.\n\nChange only the next phase's direction.  "
        let accepted = await service.resolveGate(.changesRequested(note: note), approvalID: approval.id)
        #expect(accepted?.isError == false)
        #expect(service.pendingGateApproval == nil)
        #expect(!service.hasPendingHostFollowUp)
        #expect(!service.isStreaming)
        #expect(await service.resolveGate(.changesRequested(note: "duplicate"), approvalID: approval.id) == nil)
        #expect(try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) == before)
        #expect(service.takeExternalGateDecisions(origin: .externalMCP(sessionID: UUID()), dataRoot: root).isEmpty)
        #expect(service.toolCallBlockReason(tool: .getProjectState, args: [:], origin: origin) == nil)
        let decisions = service.takeExternalGateDecisions(origin: origin, dataRoot: root)
        #expect(decisions.count == 1)
        #expect(decisions.first?.requestID == approval.id)
        #expect(decisions.first?.note == note)
        #expect(service.takeExternalGateDecisions(origin: origin, dataRoot: root).isEmpty)
        let records = service.messages.flatMap(\.hostStateRecords)
        #expect(records.filter { $0.state == .declined && $0.note == note }.count == 1)
        #expect(!service.messages.contains { $0.role == .user })
    }

    @Test("Changed request refuses a note without consuming the request, then dismisses safely")
    func changedRequestRetainsNoteAndDecision() async throws {
        let (h, root, cleanup) = try scaffold(openProject: true)
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        let service = h.editor.agentService
        _ = await h.runRaw("approve_gate", args: ["project_dir": root.path, "phase": "project_init"])
        let approval = try #require(service.pendingGateApproval)
        let file = root.appendingPathComponent(PipelineLayout.projectFile)
        var bytes = try Data(contentsOf: file); bytes.append(Data("\n".utf8)); try bytes.write(to: file)
        let draft = h.editor.decisionNoteDraft(phase: "project_init", action: .changes)
        draft.text = "Preserve the project name."; draft.open(base: "original")
        #expect(!h.editor.agentService.gateBindingIsCurrent(approval))
        #expect(await h.editor.submitDecisionNote(draft, approvalID: approval.id) == false)
        #expect(draft.text == "Preserve the project name.")
        #expect(draft.error != nil)
        #expect(service.pendingGateApproval?.id == approval.id)
        #expect(!service.hasPendingHostFollowUp)
        #expect(await service.resolveGate(.dismissed, approvalID: approval.id)?.isError == false)
        #expect(service.pendingGateApproval == nil)
    }

    @Test("A request without a document to bind stays current until that document appears")
    func aRequestWithoutADocumentIsNotOutOfDate() throws {
        let (h, root, cleanup) = try scaffold(openProject: true)
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        let service = h.editor.agentService
        let packPhase = try #require(service.nativeGateDecision(phase: "pack_only_phase"))
        #expect(packPhase.artifactFingerprint == nil)
        #expect(service.gateBindingIsCurrent(packPhase))

        let treatment = try #require(service.nativeGateDecision(phase: "treatment"))
        #expect(treatment.artifactFingerprint == nil && service.gateBindingIsCurrent(treatment))
        #expect(service.gateRequestLooksCurrent(treatment) && service.gateRequestLooksCurrent(packPhase))
        let file = root.appendingPathComponent(PipelineLayout.treatmentCurrentFile)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("A courier crosses town.".utf8).write(to: file)
        #expect(!service.gateBindingIsCurrent(treatment))
        #expect(!service.gateRequestLooksCurrent(treatment))
        #expect(service.gateBindingIsCurrent(packPhase))
    }

    @Test("The card parses the project file again only when that file changed")
    func theShownProjectIsNotParsedOnEveryRender() throws {
        let (h, _, cleanup) = try scaffold(openProject: true)
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        let service = h.editor.agentService
        let marker = try #require(h.editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
            .appendingPathComponent(DataRootResolver.projectMarker)
        let written = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: marker.path)
        let shown = try #require(service.shownDataRoot())

        // Same file, size and date with unreadable content: only a new parse would notice it.
        let size = try Data(contentsOf: marker).count
        let handle = try FileHandle(forWritingTo: marker)
        try handle.write(contentsOf: Data(repeating: UInt8(ascii: " "), count: size))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: marker.path)
        #expect(service.shownDataRoot() == shown)
        try FileManager.default.setAttributes([.modificationDate: written.addingTimeInterval(60)], ofItemAtPath: marker.path)
        #expect(service.shownDataRoot() == nil)
    }

    @Test("Unreadable versions are an error, not a missing version")
    func unreadableVersionsAreReported() throws {
        let (h, root, cleanup) = try scaffold(openProject: true)
        defer { h.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: cleanup) }
        let path = PipelineLayout.treatmentCurrentFile, current = root.appendingPathComponent(path)
        #expect(try PhaseArtifactVersion.versionedPath(path, dataRoot: root) == nil)
        try FileManager.default.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data("A courier crosses town.".utf8)
        try bytes.write(to: current)
        let first = root.appendingPathComponent(PipelineLayout.treatmentVersionFile(1))
        try bytes.write(to: first)
        #expect(try PhaseArtifactVersion.current(phase: "treatment", dataRoot: root) == 1)

        // A folder in the place of the numbered file cannot be read as a version.
        try FileManager.default.removeItem(at: first)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try PhaseArtifactVersion.versionedPath(path, dataRoot: root) }
        let fingerprint = GateArtifactFingerprint(path: path, sha256: FileDigest.sha256(of: bytes), lineageSHA256: nil, phase: "treatment")
        #expect(throws: ToolError.self) {
            try h.editor.agentService.requestGateApproval(GateApproval(phase: "treatment", dataRoot: root, declaredPack: h.editor.declaredPluginName,
                declaredBinding: h.editor.declaredPluginBinding, declaredProductionContract: h.editor.declaredProductionContract,
                artifactFingerprint: fingerprint))
        }
        #expect(h.editor.agentService.pendingGateApproval == nil)

        let folder = current.deletingLastPathComponent()
        try FileManager.default.removeItem(at: folder)
        try bytes.write(to: folder)
        #expect(throws: CocoaError.self) { try PipelineTechniqueDecision.requireRecordedBeforeTreatment(dataRoot: root) }
    }

    @Test("Unseeded Brief fields are not user edits and cannot create an empty revision")
    func unseededBriefDoesNotBlockApproval() throws {
        let original = try JSONDecoder().decode(BriefData.self, from: Data(#"{"mission":"single_release","target_platform":"Cinema","aspect_ratio":"16:9","project_mode":"generic"}"#.utf8))
        let drafts = StoryPanelDrafts()
        #expect(drafts.unappliedCommand(against: original) == nil)
        drafts.isSeeded = true; drafts.discard(brief: original)
        #expect(drafts.unappliedCommand(against: original) == nil)
        drafts.editedMission = .own("Festival short")
        #expect(drafts.unappliedCommand(against: original)?.contains("Festival short") == true)
        drafts.discard(brief: original)
        #expect(drafts.unappliedCommand(against: original) == nil)
        var refreshed = original; refreshed.targetPlatform = "Theatre"
        #expect(drafts.unappliedCommand(against: refreshed) == nil)
    }

    @Test("Sent Brief edits leave the form and return only when no new Brief took them up")
    func sentBriefEditsReturnWithoutANewBrief() throws {
        let original = try JSONDecoder().decode(BriefData.self, from: Data(#"{"mission":"single_release","target_platform":"Cinema","aspect_ratio":"16:9","project_mode":"generic"}"#.utf8))
        let drafts = StoryPanelDrafts()
        drafts.isSeeded = true; drafts.discard(brief: original)
        drafts.editedPlatform = "Festival"
        drafts.send(brief: original)
        #expect(drafts.unappliedCommand(against: original) == nil)
        drafts.settleSentEdits(brief: original)
        #expect(drafts.unappliedCommand(against: original)?.contains("Festival") == true)

        drafts.send(brief: original)
        var written = original; written.targetPlatform = "Festival"
        drafts.settleSentEdits(brief: written)
        #expect(drafts.unappliedCommand(against: written) == nil)
        #expect(drafts.sentEdits == nil)
    }

    @Test("Each Brief field settles on its own: a written one stays written, an open one and a newer edit stay with the user")
    func briefEditsMergeFieldByField() throws {
        let original = try JSONDecoder().decode(BriefData.self, from: Data(#"{"mission":"single_release","target_platform":"Cinema","aspect_ratio":"16:9","project_mode":"generic"}"#.utf8))
        let drafts = StoryPanelDrafts()
        drafts.isSeeded = true; drafts.discard(brief: original)
        drafts.editedMission = .listed("social_post")
        drafts.editedPlatform = "Festival"
        drafts.send(brief: original)
        drafts.editedAspect = "9:16"
        var written = original; written.mission = "social_post"
        let waiting = try #require(drafts.unappliedCommand(against: written))
        #expect(waiting.contains("9:16") && !waiting.contains("mission"))
        drafts.settleSentEdits(brief: written)
        let open = try #require(drafts.unappliedCommand(against: written))
        #expect(open.contains("Festival") && open.contains("9:16") && !open.contains("mission"))
        #expect(drafts.editedMission == .listed("social_post"))

        // A newer Brief moves the untouched fields of an edited form along.
        var newer = written; newer.projectMode = "multicam"
        drafts.rebase(onto: newer)
        #expect(drafts.command(against: newer)?.contains("project_mode") == false)
        #expect(drafts.editedPlatform == "Festival")
    }

    @Test("A Brief edited while its approval is checked is not approved")
    func briefEditDuringTheCheckStopsTheApproval() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeScript()
        defer { context.document.close() }
        let editor = context.editor, home = try #require(editor.workingRoot)
        let coordinator = editor.pipelinePhaseRunCoordinator
        try NativeGateWriter.rewind(projectDir: home, targetPhase: "brief", declaredPack: nil,
            declaredProductionContract: .current, executionCoordinator: coordinator)
        await editor.refreshEngineState()
        let brief = try #require(editor.brief)
        editor.storyPanelDrafts.rebase(onto: brief)
        let approval = Task {
            try await NativeGateWriter.approve(projectDir: home, phase: "brief", declaredPack: nil,
                declaredProductionContract: .current, editor: editor, executionCoordinator: coordinator)
        }
        while coordinator.activeMutation(projectRoot: context.dataRoot) == nil { await Task.yield() }
        editor.storyPanelDrafts.editedPlatform = "Festival"
        await #expect(throws: GateBlocked.self) { try await approval.value }
        #expect(try YAMLArtifactStore(dataRoot: context.dataRoot).load(Gates.self, at: PipelineLayout.gatesFile).get("brief").approved == false)
        #expect(throws: GateBlocked.self) { try editor.requireAppliedBriefEdits(phase: "brief") }
        try editor.requireAppliedBriefEdits(phase: "treatment")
    }

    /// Puts another valid Script in place: the file, its version and the recorded lineage agree.
    private func replaceScript(dataRoot: URL) throws {
        let bytes = try Data(contentsOf: dataRoot.appendingPathComponent(ScriptV1.currentPath)) + Data("\n".utf8)
        let revision = try JSONDecoder().decode(ScriptV1.self, from: bytes).header.revision
        for path in [ScriptV1.versionPath(revision), ScriptV1.currentPath] {
            try bytes.write(to: dataRoot.appendingPathComponent(path), options: .atomic)
        }
        try PipelineLineageStore.record(phase: "script",
            snapshot: HostProductionPhaseLineage.snapshot(phase: "script", dataRoot: dataRoot), dataRoot: dataRoot)
    }

    @Test("An approval covers only the Script that was there at the click, however late it is replaced")
    func scriptReplacedAfterTheClickIsNotApproved() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeScript()
        defer { context.document.close() }
        let editor = context.editor, home = try #require(editor.workingRoot), root = context.dataRoot
        let coordinator = editor.pipelinePhaseRunCoordinator
        func approve(_ reviewed: [String: String]) async throws {
            try await NativeGateWriter.approve(projectDir: home, phase: "script", declaredPack: nil,
                declaredProductionContract: .current, editor: editor, executionCoordinator: coordinator, reviewed: reviewed)
        }
        func isApproved() throws -> Bool {
            try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile).get("script").approved
        }

        // Replaced between the click and the start of the check.
        let clicked = try PhaseArtifactReadState.contents(phase: "script", dataRoot: root)
        try replaceScript(dataRoot: root)
        await #expect(throws: NativeGateWriter.WriteError.failed("Script changed during the check. Review it, then approve again.")) {
            try await approve(clicked)
        }
        #expect(try isApproved() == false)

        // Replaced while the check runs.
        let second = try PhaseArtifactReadState.contents(phase: "script", dataRoot: root)
        let approval = Task { try await approve(second) }
        while coordinator.activeMutation(projectRoot: root) == nil { await Task.yield() }
        try replaceScript(dataRoot: root)
        await #expect(throws: NativeGateWriter.WriteError.self) { try await approval.value }
        #expect(try isApproved() == false)

        // The replacement itself is approvable once it was reviewed, and the refusals left nothing locked.
        try await approve(PhaseArtifactReadState.contents(phase: "script", dataRoot: root))
        #expect(try isApproved())
    }

    @Test("A verdict set directly refuses a Script replaced while it is checked")
    func scriptReplacedDuringADirectVerdict() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeScript()
        defer { context.document.close() }
        let editor = context.editor, home = try #require(editor.workingRoot), root = context.dataRoot
        let coordinator = editor.pipelinePhaseRunCoordinator
        let approval = Task {
            try await NativeGateWriter.setState(projectDir: home, phase: "script", state: .approved, declaredPack: nil,
                declaredProductionContract: .current, editor: editor, executionCoordinator: coordinator)
        }
        while coordinator.activeMutation(projectRoot: root) == nil { await Task.yield() }
        try replaceScript(dataRoot: root)
        await #expect(throws: NativeGateWriter.WriteError.self) { try await approval.value }
        #expect(try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile).get("script").approved == false)
    }

    @Test("A second Apply keeps the edits of the first one that no Brief has taken up")
    func secondApplyKeepsTheFirstEdits() throws {
        let original = try JSONDecoder().decode(BriefData.self, from: Data(#"{"mission":"single_release","target_platform":"Cinema","aspect_ratio":"16:9","project_mode":"generic"}"#.utf8))
        func sentTwice(_ second: (StoryPanelDrafts) -> Void) -> StoryPanelDrafts {
            let drafts = StoryPanelDrafts()
            drafts.isSeeded = true; drafts.discard(brief: original)
            drafts.editedMission = .listed("social_post")
            drafts.send(brief: original)
            // The first turn has ended, its refresh has not: the form still shows the old Brief.
            second(drafts)
            drafts.send(brief: original)
            #expect(drafts.unappliedCommand(against: original) == nil)
            return drafts
        }

        let failed = sentTwice { $0.editedPlatform = "Festival" }
        failed.settleSentEdits(brief: original)
        let open = try #require(failed.unappliedCommand(against: original))
        #expect(open.contains("social_post") && open.contains("Festival"))

        let half = sentTwice { $0.editedPlatform = "Festival" }
        var written = original; written.mission = "social_post"
        #expect(half.awaitsSentEdits(in: written))
        half.settleSentEdits(brief: written)
        let rest = try #require(half.unappliedCommand(against: written))
        #expect(rest.contains("Festival") && !rest.contains("mission"))

        let corrected = sentTwice { $0.editedMission = .listed("trailer") }
        corrected.settleSentEdits(brief: original)
        #expect(corrected.editedMission == .listed("trailer"))
    }

    @Test("Brief edits applied while the approval is checked stop it, whichever way it is written, and return to the form")
    func sentBriefEditsStopTheApproval() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeScript(
            agentService: AgentService(refreshBackendStatusOnInit: false, runtimeReadinessOverride: { .upstream("This test starts no agent runtime.") }))
        defer { context.document.close() }
        let editor = context.editor, home = try #require(editor.workingRoot), root = context.dataRoot
        let coordinator = editor.pipelinePhaseRunCoordinator, drafts = editor.storyPanelDrafts
        try NativeGateWriter.rewind(projectDir: home, targetPhase: "brief", declaredPack: nil,
            declaredProductionContract: .current, executionCoordinator: coordinator)
        await editor.refreshEngineState()
        let brief = try #require(editor.brief)
        drafts.rebase(onto: brief)
        func approve(directly: Bool) async throws {
            if directly {
                try await NativeGateWriter.setState(projectDir: home, phase: "brief", state: .approved, declaredPack: nil,
                    declaredProductionContract: .current, editor: editor, executionCoordinator: coordinator)
            } else {
                try await NativeGateWriter.approve(projectDir: home, phase: "brief", declaredPack: nil,
                    declaredProductionContract: .current, editor: editor, executionCoordinator: coordinator)
            }
        }
        func isApproved() throws -> Bool {
            try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile).get("brief").approved
        }

        for directly in [false, true] {
            let approval = Task { try await approve(directly: directly) }
            while coordinator.activeMutation(projectRoot: root) == nil { await Task.yield() }
            drafts.editedPlatform = "Festival"
            // The button waits for the check and keeps the edits.
            let command = try #require(editor.pendingBriefEdits)
            let refusal = await editor.applyBriefEdits(command)
            #expect(refusal == "Wait for the current phase operation to finish.")
            #expect(drafts.sentEdits == nil && drafts.editedPlatform == "Festival")
            // Edits that reach the AI anyway leave the form clean and still stop the approval.
            drafts.send(brief: brief)
            #expect(editor.pendingBriefEdits == nil)
            await #expect(throws: GateBlocked("Apply or discard the Brief changes before approving.")) { try await approval.value }
            #expect(try isApproved() == false)
            // Nobody works on them, so the user decides about them again.
            #expect(drafts.sentEdits == nil && editor.pendingBriefEdits?.contains("Festival") == true)
            editor.discardBriefEdits()
        }

        // While the AI works on them they stay with it.
        drafts.editedPlatform = "Festival"
        drafts.send(brief: brief)
        editor.agentService.isStreaming = true
        #expect(throws: GateBlocked.self) { try editor.requireAppliedBriefEdits(phase: "brief") }
        #expect(drafts.sentEdits != nil && editor.pendingBriefEdits == nil)
        editor.agentService.isStreaming = false
        #expect(throws: GateBlocked.self) { try editor.requireAppliedBriefEdits(phase: "brief") }
        editor.discardBriefEdits()
        try await approve(directly: false)
        #expect(try isApproved())
    }

    @Test("Brief edits made during a chat approval can be applied from the card that stayed open")
    func briefEditsApplyFromTheOpenCard() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeScript(
            agentService: AgentService(refreshBackendStatusOnInit: false,
                hostFollowUpReadinessOverride: { .upstream("This test starts no agent runtime.") }, runtimeReadinessOverride: { nil }))
        defer { context.document.close() }
        let editor = context.editor, home = try #require(editor.workingRoot), root = context.dataRoot
        let service = editor.agentService, drafts = editor.storyPanelDrafts
        try NativeGateWriter.rewind(projectDir: home, targetPhase: "brief", declaredPack: nil,
            declaredProductionContract: .current, executionCoordinator: editor.pipelinePhaseRunCoordinator)
        await editor.refreshEngineState()
        let brief = try #require(editor.brief)
        drafts.rebase(onto: brief)
        service.newChat()
        let sessionID = try #require(service.currentSessionId)
        service.messages = [AgentMessage(role: .assistant, blocks: [.text("The Brief is ready.")])]
        let request = try service.requestGateApproval(GateApproval(phase: "brief", dataRoot: root, declaredProductionContract: .current,
            artifactFingerprint: GateArtifactFingerprint(path: PipelineLayout.briefFile,
                sha256: FileDigest.sha256(of: root.appendingPathComponent(PipelineLayout.briefFile)),
                lineageSHA256: try? FileDigest.sha256(of: PipelineLayout.url(PipelineLayout.lineageFile, in: root)))),
            origin: .inAppChat(sessionID: sessionID))

        drafts.editedPlatform = "Festival"
        let refused = await service.resolveGate(.approved, approvalID: request.approval.id)
        #expect(refused?.isError == true)
        #expect(service.pendingGateApproval?.id == request.approval.id)
        #expect(service.gateApprovalError?.contains("Apply or discard the Brief changes") == true)
        #expect(!service.hasPendingHostFollowUp)

        let command = try #require(editor.pendingBriefEdits)
        let failure = await editor.applyBriefEdits(command)
        #expect(failure == nil)
        #expect(service.pendingGateApproval == nil)
        #expect(service.hasPendingHostFollowUp)
        #expect(editor.pendingBriefEdits == nil && drafts.awaitsSentEdits(in: brief))
        #expect(try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile).get("brief").approved == false)
    }

    @Test("Direction drafts retain phase, action and original base across navigation")
    func directionDraftIdentity() {
        let editor = EditorViewModel()
        let treatment = editor.decisionNoteDraft(phase: "treatment", action: .changes)
        treatment.text = "Keep the scene."; treatment.open(base: "v1")
        let other = editor.decisionNoteDraft(phase: "brief", action: .changes)
        other.text = "Brief direction"
        treatment.isOpen = false
        treatment.open(base: "v2")
        #expect(editor.decisionNoteDraft(phase: "treatment", action: .changes) === treatment)
        #expect(treatment.base == "v1")
        #expect(treatment.text == "Keep the scene.")
        #expect(editor.decisionNoteDraft(phase: "treatment", action: .direction) !== treatment)
        treatment.accepted()
        #expect(treatment.text.isEmpty && !treatment.isOpen)
        #expect(other.text == "Brief direction")
    }

    // MARK: - Tool outcome (approve writes, decline does not)

    private func scaffold(openProject: Bool = false) throws -> (ToolHarness, URL, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("gate-approval-\(UUID().uuidString)", isDirectory: true)
        let home = tmp.appendingPathComponent("proj", isDirectory: true)
        let dataRoot = try CurrentProductionProjectFixture.create(at: home, name: "demo")
        let harness = ToolHarness()
        let root: URL
        if openProject { root = try harness.openProject(dataRoot: dataRoot) }
        else { root = dataRoot }
        return (harness, root, tmp)
    }

    @Test("approve_gate declined leaves the gate unwritten and tells the agent to stay on the phase")
    func declineDoesNotWrite() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dir = dataRoot.path

        // A decline wrote nothing, so it must NOT mark the document edited — otherwise the user is
        // prompted to save changes that never happened.
        var dirtied = 0
        h.editor.onPipelineChanged = { dirtied += 1 }

        let result = await h.runGate("approve_gate", args: ["project_dir": dir, "phase": "project_init"], decision: .declined)
        // A decline is NOT an error — it's a non-error result steering the agent back to the phase.
        #expect(result.isError == false)
        #expect(ToolHarness.textOf(result).contains("did not approve"))
        #expect(h.editor.agentService.pendingGateApproval == nil)
        #expect(dirtied == 0)

        // The gate was never written — project_init is still pending.
        let state = try await h.runOK("get_project_state", args: ["project_dir": dir]) as? [String: Any]
        let phases = try #require(state?["phases"] as? [[String: Any]])
        let projectInit = phases.first { $0["phase"] as? String == "project_init" }
        #expect(projectInit?["state"] as? String == "pending")
    }

    @Test("approve_gate approved writes the gate")
    func approveWrites() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let dir = dataRoot.path

        var dirtied = 0
        h.editor.onPipelineChanged = { dirtied += 1 }

        let approved = try await h.runGateOK("approve_gate", args: ["project_dir": dir, "phase": "project_init"]) as? [String: Any]
        #expect(approved?["approved"] as? Bool == true)
        #expect(h.editor.agentService.pendingGateApproval == nil)
        // A real write DID mark the document edited, so ⌘S persists it.
        #expect(dirtied == 1)

        let state = try await h.runOK("get_project_state", args: ["project_dir": dir]) as? [String: Any]
        let phases = try #require(state?["phases"] as? [[String: Any]])
        let projectInit = phases.first { $0["phase"] as? String == "project_init" }
        #expect(projectInit?["state"] as? String == "approved")
    }

    @Test("Project reload cannot replace an approval before its commit returns")
    func projectReloadDuringCommitKeepsDecisionOwnership() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let service = h.editor.agentService
        let requested = await h.runRaw("approve_gate", args: ["project_dir": dataRoot.path, "phase": "project_init"])
        #expect(!requested.isError)
        let original = try #require(service.pendingGateApproval)
        var observedCommit = false
        var replacementBlocked = false
        h.editor.onPipelineChanged = {
            observedCommit = service.gateApprovalIsWriting
            service.loadSessions(from: nil)
            do { _ = try service.requestGateApproval(GateApproval(phase: "analysis", declaredProductionContract: nil)) }
            catch is ToolError { replacementBlocked = true }
            catch { Issue.record("Unexpected replacement refusal: \(error)") }
        }
        let result = await service.resolveGate(.approved, approvalID: original.id)
        h.editor.onPipelineChanged = nil
        #expect(result?.isError == false)
        #expect(observedCommit)
        #expect(replacementBlocked)
        #expect(!service.gateApprovalIsWriting)
        let replacement = try service.requestGateApproval(GateApproval(phase: "analysis", declaredProductionContract: nil)).approval
        #expect(service.pendingGateApproval?.id == replacement.id)
        #expect(service.gateApprovalError == nil)
    }

    @Test("approval click keeps its card open when pipeline mutation owns the project")
    func approvalClickWaitsForPipelineMutation() async throws {
        let (h, dataRoot, cleanup) = try scaffold(openProject: true)
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let args: [String: Any] = [
            "project_dir": dataRoot.path,
            "phase": "project_init",
        ]
        let pending = await h.executor.execute(name: "approve_gate", args: args)
        #expect(!pending.isError)
        #expect(h.editor.agentService.pendingGateApproval?.phase == "project_init")

        let competingMutation = try #require(
            h.editor.pipelinePhaseRunCoordinator.beginMutation(
                projectRoot: dataRoot,
                label: "record_render"
            )
        )
        let blockedResult = await h.editor.agentService.resolveGate(.approved, approvalID: h.editor.agentService.pendingGateApproval?.id ?? "missing")
        let blocked = try #require(blockedResult)
        #expect(blocked.isError)
        #expect(ToolHarness.textOf(blocked).contains("record_render"))
        #expect(h.editor.agentService.pendingGateApproval?.phase == "project_init")

        h.editor.pipelinePhaseRunCoordinator.endMutation(
            projectRoot: dataRoot,
            id: competingMutation
        )
        let approvedResult = await h.editor.agentService.resolveGate(.approved, approvalID: h.editor.agentService.pendingGateApproval?.id ?? "missing")
        let approved = try #require(approvedResult)
        #expect(!approved.isError)
        #expect(h.editor.agentService.pendingGateApproval == nil)
    }
}
