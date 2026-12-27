import Foundation
import Testing

@testable import NexGenVideo

@MainActor
@Suite("Project model choice: single-offer scope, confirm-time checks and unreadable preferences")
struct ProjectModelChoiceEdgeCaseTests {
    private static let kling = "fal-ai/kling-video/v2.5-turbo/pro/text-to-video"
    private static let veo = "fal-ai/veo3"
    private static let fal = ProviderActivation(active: [.init(provider: .fal, transport: .api)])
    private static let newer = Data(#"{"schema":2,"preferred":{"video_from_text":{"id":"fal-ai/veo3"}}}"#.utf8)

    private func catalog() throws -> ModelCatalog {
        let catalog = ModelCatalog()
        catalog.load(entries: try [Self.kling, Self.veo].map { id in try #require(FalModelRegistry.model(for: id)?.entry) })
        return catalog
    }

    /// An editor whose agent checks model choices against `catalog` with `activation`.
    private func editor(activation: ProviderActivation, catalog: ModelCatalog) -> EditorViewModel {
        let service = AgentService(refreshBackendStatusOnInit: false, toolExecutorFactory: { editor in
            ToolExecutor(
                editor: editor,
                enforceHardGates: false,
                providerActivation: { activation },
                modelCatalog: catalog,
                catalogReadiness: { false },
                catalogDiscoveryProgress: { .idle },
                isModelEnabled: { _ in true },
                modelSetupChoices: { ModelSetupChoices() }
            )
        })
        return EditorViewModel(agentService: service)
    }

    private var plan: ProjectModelChoicePlan {
        ProjectModelChoicePlan(task: .videoFromText, modelIDs: [Self.kling, Self.veo], proposedID: Self.kling, currentID: nil)
    }

    private func answer(_ scope: ProjectModelChoicePlan.Scope) -> AgentDialogResult {
        AgentDialogResult(selectedLabels: [:], toggles: [:], direction: "",
                          selectedOptionIDs: ["model": [Self.kling], "scope": [scope.rawValue]])
    }

    // MARK: - Spend approval with one offer

    @Test("a single preselected offer still offers Always in This Project, outside the hidden Change model")
    func scopeStaysReachableWithOneOffer() {
        typealias Placement = SpendApprovalSelection.ScopePlacement
        #expect(!SpendApprovalSelection.offersModelChange(optionCount: 1, hasSelection: true))
        #expect(SpendApprovalSelection.offersModelChange(optionCount: 2, hasSelection: true))
        #expect(SpendApprovalSelection.offersModelChange(optionCount: 1, hasSelection: false))
        #expect(!SpendApprovalSelection.offersModelChange(optionCount: 0, hasSelection: false))

        #expect(SpendApprovalSelection.scopePlacement(optionCount: 1, hasSelection: true, offersProjectScope: true)
            == Placement.standalone)
        #expect(SpendApprovalSelection.scopePlacement(optionCount: 3, hasSelection: true, offersProjectScope: true)
            == Placement.modelChange)
        #expect(SpendApprovalSelection.scopePlacement(optionCount: 1, hasSelection: true, offersProjectScope: false)
            == Placement.hidden)
        for count in 0...3 {
            for hasSelection in [true, false] {
                let placement = SpendApprovalSelection.scopePlacement(
                    optionCount: count, hasSelection: hasSelection, offersProjectScope: true)
                let expected: Placement = SpendApprovalSelection.offersModelChange(
                    optionCount: count, hasSelection: hasSelection) ? .modelChange : .standalone
                #expect(placement == expected, "never only inside a hidden Change model: \(count), \(hasSelection)")
            }
        }
    }

    // MARK: - Confirming a waiting or restored model choice

    @Test("a model choice is checked against what can run when the user confirms it")
    func decisionChecksWhatCanRunNow() async throws {
        let catalog = try catalog()
        let plan = self.plan
        let selections: [String: Set<String>] = ["model": [Self.kling], "scope": ["this_time"]]
        let runnable = await catalog.currentIndex(activation: Self.fal)
        #expect(try plan.decision(from: selections, index: runnable)
            == ProjectModelChoicePlan.Decision(modelID: Self.kling, scope: .thisTime))

        let offline = await catalog.currentIndex(activation: ProviderActivation(active: []))
        do {
            _ = try plan.decision(from: selections, index: offline)
            Issue.record("a model no connected provider can run was accepted")
        } catch let error as ToolError {
            #expect(error.message.contains("can't be used. None of your connected providers can run it. Choose another model."))
        }
        #expect(throws: ToolError.self) { try plan.decision(from: selections, index: .empty) }
    }

    @Test("Use Model keeps a restored choice open with the reason when its model can no longer run")
    func confirmRefusesAModelThatCanNoLongerRun() async throws {
        let dialog = plan.dialog(reason: "It fits the brief.", displayName: { ModelCatalog.deriveLogicalId($0) })
        let offline = ProviderActivation(active: []), catalog = try catalog()
        await catalog.currentIndex(activation: offline)
        let editor = editor(activation: offline, catalog: catalog)
        let service = editor.agentService
        try service.presentDialog(dialog, origin: .inAppChat(sessionID: UUID()))

        service.submitDialog(dialog, result: answer(.always))
        #expect(service.pendingDialog?.id == dialog.id, "the user can pick another model")
        #expect(service.dialogSubmissionError?.contains("None of your connected providers can run it.") == true)
        #expect(editor.projectModelPreferences == ProjectModelPreferences())

        service.submitDialog(dialog, result: answer(.thisTime))
        #expect(service.pendingDialog?.id == dialog.id)
        #expect(service.oneTimeModelChoices.isEmpty)

        for unfinished in [ModelCatalog(), try self.catalog()] {
            let loading = self.editor(activation: Self.fal, catalog: unfinished)
            try loading.agentService.presentDialog(dialog, origin: .inAppChat(sessionID: UUID()))
            loading.agentService.submitDialog(dialog, result: answer(.thisTime))
            #expect(loading.agentService.pendingDialog?.id == dialog.id)
            #expect(loading.agentService.dialogSubmissionError == "Models are still loading. Try again in a moment.")
        }
    }

    @Test("Use Model confirms a runnable choice; Always keeps unreadable preferences unless the user replaces them")
    func confirmAppliesARunnableChoiceAndKeepsUnreadablePreferences() async throws {
        let dialog = plan.dialog(reason: "It fits the brief.", displayName: { ModelCatalog.deriveLogicalId($0) })
        let catalog = try catalog()
        await catalog.currentIndex(activation: Self.fal)
        let editor = editor(activation: Self.fal, catalog: catalog)
        let service = editor.agentService
        editor.projectModelPreferences = ProjectModelPreferences.decode(Self.newer)
        editor.confirmReplacingUnreadableModelPreferences = { false }
        let session = UUID()
        try service.presentDialog(dialog, origin: .inAppChat(sessionID: session))

        service.submitDialog(dialog, result: answer(.always))
        #expect(service.pendingDialog?.id == dialog.id)
        #expect(service.dialogSubmissionError?.contains("Preferred models kept.") == true)
        #expect(try editor.projectModelPreferences.encoded() == Self.newer)

        service.submitDialog(dialog, result: answer(.thisTime))
        #expect(service.pendingDialog == nil)
        #expect(service.dialogSubmissionError == nil)
        #expect(service.oneTimeModelChoices
            == [OneTimeModelChoice(sessionID: session, task: .videoFromText, modelID: Self.kling)])
        #expect(try editor.projectModelPreferences.encoded() == Self.newer)
    }
}
