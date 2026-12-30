import Foundation

extension ToolExecutor {
    func recordStoryVariantsTool(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let root = try resolveDataRoot(args, editor: editor)
        let packName = try editor.pipelineAgentHarness.guardStoryVariants(editor: editor, dataRoot: root)
        let variants = try TreatmentVariants.parse(args, hasSong: packName == "musicvideo")
        // A choice counts only for the cards the user saw.
        if (try? TreatmentVariants.load(dataRoot: root)) != variants {
            try PhaseDecisionLedger.forget(sectionIDs: [TreatmentVariants.sectionID, TreatmentVariants.directionID],
                phase: "treatment", dataRoot: root)
        }
        try variants.save(dataRoot: root)
        await editor.refreshEngineState()
        let options = variants.variants.map { "\($0.id) “\($0.title)”" }.joined(separator: ", ")
        return .ok("Recorded \(variants.variants.count) story variants; the Treatment workspace shows them as cards. "
            + "Now call show_dialog with workflowDecision=treatment_variant: one single-select treatment_variant section "
            + "with allowsCustom true and exactly these options in order: \(options); "
            + "then one text section with id \(TreatmentVariants.directionID) and required false; the host words it. Leave out projection. Then STOP and wait for the choice.")
    }
}
