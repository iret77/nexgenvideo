import Foundation
import Testing
@testable import NexGenVideo

@Suite("Requested generation model selection")
@MainActor
struct SpendRequestedModelTests {
    private func option(_ id: String, provider: GenerationProvider) -> SpendOption {
        .init(modelId: id, modelName: id,
            target: .init(modelId: id, provider: provider, endpoint: id, binding: nil),
            requiresCatalogAvailability: false)
    }

    @Test func recommendationKeepsTheRequestedModelAcrossProviderAndOptionOrder() {
        let other = option("other-model", provider: .fal)
        let requested = option("requested-model", provider: .fal)
        let unavailableDefault = option("requested-model", provider: .runway).target
        for choices in [[other, requested], [requested, other]] {
            #expect(SpendOptionBuilder.recommended(from: choices, currentModelId: requested.modelId,
                defaultTarget: unavailableDefault) == requested)
        }
        #expect(SpendOptionBuilder.recommended(from: [other], currentModelId: requested.modelId,
            defaultTarget: unavailableDefault) == nil)
    }

    @Test func unavailableRequestedModelRequiresAnExplicitChoiceEvenWithinTheAutoApproveLimit() async throws {
        let suite = "ngv-requested-model-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(CostGuard.autoApproveCentsRange.upperBound, forKey: CostGuard.autoApproveKey)
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false)
        let editor = EditorViewModel(agentService: service)
        let executor = ToolExecutor(editor: editor, enforceHardGates: false, spendApprovalDefaults: defaults)
        let alternative = option("other-model", provider: .fal)
        let (generation, package) = try await GenerationPackageFixture.prepare(editor: editor, model: alternative.modelId)
        #expect(package.payload.target == alternative.target)
        #expect(!CostGuard.needsApproval(estimate: package.payload.estimate,
            limitCents: CostGuard.autoApproveLimitCents(defaults: defaults)))
        var dispatches = 0
        try await executor.awaitModelIndex()
        let result = try await executor.withSpendApproval(editor,
            currentModelId: "requested-model", currentModelName: "Requested model",
            actionLabel: "Generate image", selectionScope: .image, pipelineTool: .generateImage,
            origin: .direct, currentIsCompatible: false,
            noCompatibleModelReason: "The requested model does not support these reference inputs.",
            alternatives: { [] }, exactOptions: { [alternative] },
            prepare: { _, _ in
                AgentPreparedGeneration(package: package, generation: generation) {
                    dispatches += 1
                    return .ok("unexpected generation")
                }
            })
        #expect(result.turnDisposition == .suspendTurn)
        #expect(dispatches == 0)
        let approval = try #require(service.pendingSpendApproval)
        #expect(approval.modelRequirement?.modelId == "requested-model")
        #expect(approval.modelRequirement?.unavailableReason?.contains("reference inputs") == true)
        #expect(approval.recommendedOptionId.isEmpty)
        #expect(approval.options == [alternative])
        #expect(SpendApprovalSelection.optionID(approval: approval, current: "").isEmpty)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }
}
