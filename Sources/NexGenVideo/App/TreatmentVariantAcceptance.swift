import AppKit
import NexGenEngine

/// Treatment variants are chosen from cards in the actual Treatment workspace, never from bare dialog labels.
@MainActor
enum TreatmentVariantAcceptance {
    static func run(context: ProductionPlanningAcceptanceFixture.Context, driver: ProductionVisualSourcesDriver) async throws {
        let editor = context.editor
        let service = editor.agentService
        let window = driver.window
        try await driver.wait("Treatment workspace before variants", seconds: 30) {
            editor.projectState?.nextPhaseName == "treatment" && editor.cockpitTab == .treatment && !service.isStreaming
        }
        if try ProductionTechniqueStoreV1.load(dataRoot: context.dataRoot) == nil {
            try await recordTechnique(context: context, driver: driver)
        }
        try await present(pathDialog, context: context)
        guard let path = service.pendingDialog, path.workflowDecision == .treatmentPath else {
            throw GateBlocked("The Treatment path choice was not presented.")
        }
        let ownWords = "Keep it close to the lyrics"
        service.submitDialog(path, result: AgentDialogResult(selectedLabels: [:], toggles: [:], direction: "",
            customValues: ["treatment_path": ownWords]))
        try await driver.wait("Treatment path answered in own words") { service.pendingDialog == nil && service.submittingDialogID == nil && !service.isStreaming }
        let ownWordsTextRefusal = try await refusal(singleLineTextDialog, context: context)
        try await present(pathDialog, context: context)
        guard let asked = service.pendingDialog, let label = AgentDialog.treatmentPathLabels["agent_proposal"],
              asked.sections.first?.kind.options?.first?.label == label else {
            throw GateBlocked("The host did not word the Treatment path choice.")
        }
        service.submitDialog(asked, result: AgentDialogResult(selectedLabels: ["treatment_path": [label]],
            toggles: [:], direction: "", selectedOptionIDs: ["treatment_path": ["agent_proposal"]]))
        try await driver.wait("Treatment path answered") { service.pendingDialog == nil && service.submittingDialogID == nil && !service.isStreaming }
        let textRefusal = try await refusal(singleLineTextDialog, context: context)

        let blindDialog = try await refusal(bareLabelDialog, context: context)
        let unrecordedDialog = try await refusal(variantDialog(titles: variants.map { $0["title"] as! String }), context: context)
        _ = try await ProductionPlanningAcceptanceFixture.run(TreatmentVariants.toolName, args: ["variants": variants], in: context)
        guard let recorded = try TreatmentVariants.load(dataRoot: context.dataRoot), recorded.variants.count == variants.count else {
            throw GateBlocked("record_story_variants did not keep the variants as the Treatment candidate artifact.")
        }
        let mismatchedDialog = try await refusal(variantDialog(titles: ["A · Gifts", "B · Prisoner"]), context: context)
        try await present(variantDialog(titles: recorded.variants.map(\.title)), context: context)
        try await requireCards(recorded, driver: driver, window: window, label: "story variant cards beside the variant dialog")
        try driver.capture("treatment-variant-cards", target: window)

        // A relaunch loses in-memory decisions; the saved package keeps the variants and the chosen path.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            context.document.save(to: context.packageURL, ofType: VideoProject.typeIdentifier, for: .saveOperation) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        let saved = DataRootResolver.dataRoot(of: context.packageURL).flatMap { try? TreatmentVariants.load(dataRoot: $0) }
        guard saved == recorded else { throw GateBlocked("Saving the project lost the recorded story variants.") }
        let chosen = recorded.variants[1]
        let reopened = try await chooseAfterReopening(chosen, of: recorded, context: context, driver: driver)
        window.makeKeyAndOrderFront(nil)
        try await requireCards(recorded, driver: driver, window: window, label: "story variant cards after the other window closed")
        try await choose(chosen, service: service, driver: driver)
        try driver.record("treatment variants chosen in the workspace", fields: [
            "variants": recorded.variants.map(\.id), "chosen": chosen.id, "reopenedProject": reopened,
            "ownWordsTextRefusal": ownWordsTextRefusal, "agentPathTextRefusal": textRefusal,
            "blindDialogRefusal": blindDialog, "unrecordedDialogRefusal": unrecordedDialog,
            "mismatchedDialogRefusal": mismatchedDialog, "savedVariantsSHA256": try FileDigest.sha256(
                of: TreatmentVariants.url(dataRoot: context.dataRoot)),
        ])
    }

    private static func choose(_ chosen: TreatmentVariants.Variant, service: AgentService,
                               driver: ProductionVisualSourcesDriver) async throws {
        let window = driver.window
        guard let pending = service.pendingDialog else { throw GateBlocked("The variant dialog disappeared before its choice.") }
        let messagesBeforeChoice = service.messages.count
        try await driver.click("treatment.variant.choose." + chosen.id, in: window)
        try await driver.wait("story variant selected without confirming") {
            service.pendingDialog?.id == pending.id && service.submittingDialogID == nil
                && service.dialogChoiceSelections[TreatmentVariants.sectionID] == [chosen.id]
                && service.messages.count == messagesBeforeChoice
                && driver.text("agent.dialog.choice." + TreatmentVariants.sectionID + "." + chosen.id, in: window) == "selected"
        }
        try driver.record("variant selection awaits the decision bar", fields: ["selected": chosen.id,
            "requestID": pending.id, "messagesBefore": messagesBeforeChoice, "messagesAfter": service.messages.count])
        try await driver.click("agent.dialog.confirm", in: window)
        try await driver.wait("story variant chosen from its card") {
            service.pendingDialog == nil && service.submittingDialogID == nil && !service.isStreaming
                && service.messages.last(where: { $0.role == .user })?.blocks.contains(where: {
                    if case .text(let text) = $0 { return text.contains(chosen.title) }
                    return false
                }) == true
        }
    }

    /// Opens the saved project in its own window with a new agent service and answers the restored choice there.
    /// The copy has its own identity, so the original window stays open for the rest of the acceptance.
    private static func chooseAfterReopening(_ chosen: TreatmentVariants.Variant, of recorded: TreatmentVariants,
                                             context: ProductionPlanningAcceptanceFixture.Context,
                                             driver original: ProductionVisualSourcesDriver) async throws -> String {
        let copy = context.packageURL.deletingLastPathComponent()
            .appendingPathComponent("Treatment reopen \(UUID().uuidString).\(context.packageURL.pathExtension)")
        try FileManager.default.copyItem(at: context.packageURL, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let identity = try ProjectIdentity.regenerate(at: copy)
        let runtime = MusicvideoHostFlowAcceptance.RecordingRuntime(backend: .claudeCode)
        let reopened = try await VideoProject.load(from: copy, agentService: AgentService(backend: .claudeCode,
            refreshBackendStatusOnInit: false, runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { nil }))
        NSDocumentController.shared.addDocument(reopened)
        defer { reopened.close(); reopened.editorViewModel.releaseWorkingCopy() }
        reopened.makeWindowControllers()
        reopened.showWindows()
        await reopened.generationRestorationTask?.value
        guard let window = reopened.windowControllers.compactMap({ $0 as? EditorWindowController }).first?.window else {
            throw GateBlocked("The reopened project has no document window.")
        }
        window.setContentSize(AppTheme.Window.projectMin)
        window.appearance = NSAppearance(named: .darkAqua)
        window.makeKeyAndOrderFront(nil)
        let editor = reopened.editorViewModel
        await editor.refreshEngineState()
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              try TreatmentVariants.load(dataRoot: root) == recorded,
              try editor.pipelineAgentHarness.openTreatmentPath(dataRoot: root) == .agentProposal,
              let pending = editor.agentService.pendingDialog, pending.workflowDecision == .treatmentVariant else {
            throw GateBlocked("Reopening the project lost the story variants, their open choice or the chosen Treatment path.")
        }
        try editor.pipelineAgentHarness.guardAgentDecision(pending, editor: editor)
        let driver = ProductionVisualSourcesDriver(window: window, output: original.output, name: original.name + "-treatment-reopened")
        try await requireCards(recorded, driver: driver, window: window, label: "story variant cards in the reopened project")
        try driver.capture("treatment-variant-cards", target: window)
        try await choose(chosen, service: editor.agentService, driver: driver)
        guard try recorded.isChosen(in: PhaseDecisionLedger.current(phase: "treatment", dataRoot: root)) else {
            throw GateBlocked("The reopened project did not keep the chosen story variant.")
        }
        return identity
    }

    private static func recordTechnique(context: ProductionPlanningAcceptanceFixture.Context,
                                        driver: ProductionVisualSourcesDriver) async throws {
        let service = context.editor.agentService
        let reason = OwnerFlowData.promptTechniqueReason
        let count = service.messages.count
        try await OwnerFlowData.recordPromptTechnique(in: context)
        guard service.pendingDialog == nil, service.messages.count == count,
              let state = try ProductionTechniqueStoreV1.load(dataRoot: context.dataRoot), let decision = state.current,
              state.decisions.count == 1, decision.technique == .blockStructure, decision.status == .assumed,
              decision.recommended == .blockStructure, decision.phase == "treatment", decision.reason == reason,
              decision.answer == nil else {
            throw GateBlocked("Treatment did not record the recommendation without a dialog.")
        }
        let editor = context.editor
        let previous = editor.showsAgentActivity
        defer { editor.showsAgentActivity = previous }
        editor.showsAgentActivity = true
        try await driver.click("agent.decisions", in: driver.window)
        let row = "agent.decision.answer.technique-1"
        try await driver.wait("automatic choice in Decisions") {
            driver.text(row + ".value", in: driver.window) == "Block structure"
                && driver.text(row + ".note", in: driver.window) == reason
        }
        try await driver.reveal(row + ".note", in: driver.window)
        try driver.visible([row + ".value", row + ".note"], in: driver.window)
        try driver.capture("production-technique", target: driver.window)
        try await driver.click("agent.activity", in: driver.window)
        try driver.record("prompting technique recorded without a dialog", fields: [
            "technique": decision.technique.rawValue, "status": decision.status.rawValue,
            "recommended": decision.recommended.rawValue, "phase": decision.phase,
            "stateSHA256": try FileDigest.sha256(of: ProductionTechniqueStoreV1.url(dataRoot: context.dataRoot)),
        ])
    }

    private static func requireCards(_ recorded: TreatmentVariants, driver: ProductionVisualSourcesDriver,
                                     window: NSWindow, label: String) async throws {
        try await driver.wait(label) {
            recorded.variants.allSatisfy { variant in
                driver.text("treatment.variant." + variant.id, in: window)
                    == [variant.title, variant.logline, variant.approach].joined(separator: "\n")
                    && driver.state("treatment.variant.choose." + variant.id, in: window) == true
            }
        }
        try await driver.reveal("treatment.variant.choose." + recorded.variants[0].id, in: window)
        try driver.visible(recorded.variants.map { "treatment.variant.choose." + $0.id }, in: window)
    }

    private static func present(_ args: [String: Any], context: ProductionPlanningAcceptanceFixture.Context) async throws {
        let result = await context.executor.execute(name: "show_dialog", args: args)
        guard !result.isError, result.turnDisposition == .suspendTurn else {
            throw GateBlocked("The host refused a valid Treatment dialog: " + text(result))
        }
    }

    private static func refusal(_ args: [String: Any], context: ProductionPlanningAcceptanceFixture.Context) async throws -> String {
        let pending = context.editor.agentService.pendingDialog?.id
        let result = await context.executor.execute(name: "show_dialog", args: args)
        guard result.isError, context.editor.agentService.pendingDialog?.id == pending else {
            throw GateBlocked("A story choice was shown without its variants visible in the Treatment workspace.")
        }
        return text(result)
    }

    private static func text(_ result: ToolResult) -> String {
        result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
    }

    private static let variants: [[String: Any]] = [
        ["id": "gifts", "title": "Gifts", "logline": "A courier delivers wrapped light to strangers across one night.",
         "approach": "Narrative road movie in cool night tones, performer as the courier.",
         "song_use": "Each measured section is one delivery; the chorus lyrics land on the unwrapping.",
         "key_images": ["A parcel glowing on a wet street", "Hands opening paper in a doorway"]],
        ["id": "prisoner", "title": "Prisoner", "logline": "A performer sings inside a shrinking room until the walls give way.",
         "approach": "Abstract performance piece with hard side light and a single set.",
         "song_use": "The room tightens section by section and opens on the final lyric line.",
         "key_images": ["Walls closing in on a microphone", "Daylight through a split wall"]],
    ]

    private static let pathDialog: [String: Any] = [
        "title": "Choose how to develop the treatment", "workflowDecision": "treatment_path",
        "sections": [["id": "treatment_path", "label": "Who develops the treatment?", "type": "choices", "allowsCustom": true,
            "options": [["id": "agent_proposal", "label": "Create variants for me"],
                        ["id": "user_supplied", "label": "I will supply a treatment"]]]],
    ]

    private static let singleLineTextDialog: [String: Any] = [
        "title": "Your treatment",
        "sections": [["id": "treatment", "label": "What is your treatment?", "type": "text"]],
    ]

    private static let bareLabelDialog: [String: Any] = [
        "title": "Choose a story variant",
        "sections": [["id": "variant", "label": "Which variant should I develop?", "type": "choices", "allowsCustom": true,
            "options": [["id": "a", "label": "A · Gifts"], ["id": "b", "label": "B · Prisoner"]]]],
    ]

    private static func variantDialog(titles: [String]) -> [String: Any] {
        ["title": "Choose a story variant", "workflowDecision": "treatment_variant",
         "sections": [["id": TreatmentVariants.sectionID, "label": "Which variant should I develop?", "type": "choices",
            "allowsCustom": true, "options": zip(variants, titles).map { ["id": $0["id"] as! String, "label": $1] }],
            ["id": "direction", "label": "What should change in it?", "type": "text", "required": false]]]
    }
}
