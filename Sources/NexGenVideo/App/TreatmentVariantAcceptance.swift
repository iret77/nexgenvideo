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
        // A project pinned to knowledge with the technique menu starts Treatment only after the director's answer.
        if try ProductionTechniqueStoreV1.offersMenu(dataRoot: context.dataRoot),
           try ProductionTechniqueStoreV1.load(dataRoot: context.dataRoot) == nil {
            try await chooseTechnique(context: context, driver: driver)
        }
        try await present(pathDialog, context: context)
        guard let path = service.pendingDialog, path.workflowDecision == .treatmentPath else {
            throw GateBlocked("The Treatment path choice was not presented.")
        }
        service.submitDialog(path, result: AgentDialogResult(selectedLabels: ["treatment_path": ["Create variants for me"]],
            toggles: [:], direction: "", selectedOptionIDs: ["treatment_path": ["agent_proposal"]]))
        try await driver.wait("Treatment path answered") { service.pendingDialog == nil && service.submittingDialogID == nil && !service.isStreaming }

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
        editor.pipelineAgentHarness.reset()
        guard let pending = service.pendingDialog else { throw GateBlocked("The variant dialog disappeared before its choice.") }
        try editor.pipelineAgentHarness.guardAgentDecision(pending, editor: editor)
        await editor.refreshEngineState()
        try await requireCards(recorded, driver: driver, window: window, label: "story variant cards after resume")

        let chosen = recorded.variants[1]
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
        try driver.record("treatment variants chosen in the workspace", fields: [
            "variants": recorded.variants.map(\.id), "chosen": chosen.id,
            "blindDialogRefusal": blindDialog, "unrecordedDialogRefusal": unrecordedDialog,
            "mismatchedDialogRefusal": mismatchedDialog, "savedVariantsSHA256": try FileDigest.sha256(
                of: TreatmentVariants.url(dataRoot: context.dataRoot)),
        ])
    }

    /// The director takes the recommended technique from the actual menu, without the unsure test.
    private static func chooseTechnique(context: ProductionPlanningAcceptanceFixture.Context,
                                        driver: ProductionVisualSourcesDriver) async throws {
        let service = context.editor.agentService
        let window = driver.window
        let recommended = techniqueMenu[0]
        let choices = techniqueMenu.map { "agent.dialog.choice." + PipelineTechniqueDecision.sectionID + "." + $0.rawValue }
        try await present(techniqueDialog, context: context)
        try await driver.wait("prompting technique menu visible") {
            driver.text("agent.dialog.title", in: window) == techniqueTitle
                && choices.allSatisfy { driver.text($0, in: window) != nil }
        }
        guard let shown = service.pendingDialog, shown.workflowDecision == .productionTechnique,
              let section = shown.sections.first, section.id == PipelineTechniqueDecision.sectionID,
              case .choices(let options, _) = section.kind, options.map(\.id) == techniqueMenu.map(\.rawValue) else {
            throw GateBlocked("The prompting technique menu was not presented with the recommended technique first.")
        }
        guard choices.allSatisfy({ driver.text($0, in: window) == "unselected" }) else {
            throw GateBlocked("The prompting technique menu preselected a technique; it has no default.")
        }
        try await driver.click(choices[0], in: window)
        try await driver.wait("recommended technique selected natively") { driver.text(choices[0], in: window) == "selected" }
        try driver.capture("production-technique", target: window)
        try await driver.click("agent.dialog.confirm", in: window)
        try await driver.wait("prompting technique answered") {
            service.dialogSubmissionError != nil
                || (service.pendingDialog == nil && service.submittingDialogID == nil && !service.isStreaming)
        }
        if let error = service.dialogSubmissionError {
            throw GateBlocked("The app refused the director's prompting technique: " + error)
        }
        guard let state = try ProductionTechniqueStoreV1.load(dataRoot: context.dataRoot), let decision = state.current,
              state.decisions.count == 1, decision.technique == recommended, decision.status == .confirmed,
              decision.recommended == recommended, decision.phase == "treatment", decision.reason == techniqueReason,
              decision.answer.selectedOptionIDs == [recommended.rawValue] else {
            throw GateBlocked("The director's prompting technique was not recorded as the project's confirmed technique.")
        }
        try driver.record("prompting technique chosen natively", fields: [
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

    // SKILL rule 4: B when a project steers many axes, as the chosen director style does; C is for medium looks, not live action.
    private static let techniqueMenu: [ProductionTechniqueV1] = [.blockStructure, .captionSpine, .masterStyleBlock]
    private static let techniqueReason = "The director style steers composition, camera, light, color and timing at once, so explicit per-axis blocks fit."
    private static let techniqueTitle = "Prompting technique"
    private static let techniqueOptions: [[String: String]] = techniqueMenu.map { ["id": $0.rawValue, "label": $0.rawValue + " — " + $0.title] }

    private static let techniqueDialog: [String: Any] = [
        "title": techniqueTitle, "workflowDecision": "production_technique", "intro": techniqueReason,
        "sections": [["id": PipelineTechniqueDecision.sectionID, "label": "Which prompting technique should the film use?",
                      "type": "choices", "options": techniqueOptions],
                     ["id": PipelineTechniqueDecision.testSectionID, "label": "I'm unsure: test the candidates on one beat",
                      "type": "toggle"]],
    ]

    private static let pathDialog: [String: Any] = [
        "title": "Choose how to develop the treatment", "workflowDecision": "treatment_path",
        "sections": [["id": "treatment_path", "label": "Who develops the treatment?", "type": "choices", "allowsCustom": true,
            "options": [["id": "agent_proposal", "label": "Create variants for me"],
                        ["id": "user_supplied", "label": "I will supply a treatment"]]]],
    ]

    private static let bareLabelDialog: [String: Any] = [
        "title": "Choose a story variant",
        "sections": [["id": "variant", "label": "Which variant should I develop?", "type": "choices", "allowsCustom": true,
            "options": [["id": "a", "label": "A · Gifts"], ["id": "b", "label": "B · Prisoner"]]]],
    ]

    private static func variantDialog(titles: [String]) -> [String: Any] {
        ["title": "Choose a story variant", "workflowDecision": "treatment_variant",
         "textField": ["placeholder": "Direction (optional)"],
         "sections": [["id": TreatmentVariants.sectionID, "label": "Which variant should I develop?", "type": "choices",
            "allowsCustom": true, "options": zip(variants, titles).map { ["id": $0["id"] as! String, "label": $1] }]]]
    }
}
