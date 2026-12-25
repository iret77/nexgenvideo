import Foundation
import NexGenEngine
import Testing

@testable import NexGenVideo

// `.serialized`: these tests share the global spend-selection defaults that `requestSpendApproval` reads.
@Suite("CostGuard — the user's final word on paid agent renders (M7)", .serialized)
struct CostGuardTests {

    @MainActor
    private final class RefreshableApprovalFixture {
        let approval: SpendApproval
        let initial: SpendOption
        let discovered: SpendOption
        var includeDiscovered = false

        init(approval: SpendApproval, initial: SpendOption, discovered: SpendOption) {
            self.approval = approval
            self.initial = initial
            self.discovered = discovered
        }

        func currentApproval() -> SpendApproval {
            SpendApproval(
                id: approval.id,
                recommendedOptionId: initial.id,
                options: includeDiscovered ? [initial, discovered] : [initial],
                actionLabel: approval.actionLabel
            )
        }
    }

    @MainActor
    private final class PendingExecutionFixture {
        private var continuation: CheckedContinuation<Void, Never>?
        private(set) var didStart = false

        func wait() async {
            didStart = true
            await withCheckedContinuation { continuation = $0 }
        }

        func finish() {
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor
    private final class HostFollowUpFixture {
        var readinessError: AgentStreamError?
        private(set) var sent: [String] = []

        func send(_ text: String, imageBlocks: [[String: Any]]) -> Bool {
            sent.append(text)
            return true
        }
    }

    @MainActor
    private func waitUntil(_ predicate: @MainActor () -> Bool) async {
        for _ in 0..<1_000 {
            if predicate() { return }
            await Task.yield()
        }
        Issue.record("Timed out waiting for the spend state to settle")
    }

    private func option(
        modelId: String,
        name: String,
        provider: GenerationProvider
    ) -> SpendOption {
        let binding = ProviderBinding(
            provider: provider,
            transport: .api,
            kind: .generation,
            providerRef: modelId,
            billing: .perCall
        )
        return SpendOption(
            modelId: modelId,
            modelName: name,
            target: ResolvedGenerationTarget(
                modelId: modelId,
                provider: provider,
                endpoint: modelId,
                binding: binding
            ),
            requiresCatalogAvailability: false
        )
    }

    @MainActor
    private func quote(usd: Double, eur: Double) -> GenerationBudgetGuard.QuoteLoader {
        { _, _ in
            GenerationMoney(nativeAmount: usd, nativeCurrency: "USD", eurAmount: eur, eurPerNativeUnit: eur / usd,
                exchangeRateDate: "2026-12-04", pricingSource: "https://api.fal.ai/v1/models/pricing",
                exchangeRateSource: "fixture://ecb")
        }
    }

    /// One agent render through the real approval decision, with the limit in isolated defaults.
    @MainActor
    private func agentRender(
        provider: GenerationProvider,
        limitCents: Int?,
        legacyCredits: Int? = nil,
        preparationError: ToolError? = nil,
        replacedModelChoice: SpendModelRequirement? = nil,
        quoteLoader: @escaping GenerationBudgetGuard.QuoteLoader
    ) async throws -> (
        estimate: GenerationMoney?, preparations: Int, dispatches: Int, cancels: Int, approval: SpendApproval?
    ) {
        let suite = "ngv-cost-guard-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if let limitCents { defaults.set(limitCents, forKey: CostGuard.autoApproveKey) }
        if let legacyCredits { defaults.set(legacyCredits, forKey: "agentAutoApproveCredits") }
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false)
        let editor = EditorViewModel(agentService: service)
        let generation = try await GenerationPackageFixture.unreviewed(editor: editor, provider: provider)
        let option = SpendOption(modelId: generation.target.modelId, modelName: "Fixture image",
            target: generation.target, requiresCatalogAvailability: false)
        let executor = ToolExecutor(editor: editor, enforceHardGates: false, spendApprovalDefaults: defaults)
        var estimate: GenerationMoney?
        var preparations = 0
        var dispatches = 0
        var cancels = 0
        let result = try await executor.withSpendApproval(editor, currentModelId: option.modelId,
            currentModelName: option.modelName, actionLabel: "Generate image", selectionScope: .image,
            pipelineTool: .generateImage, origin: .direct, alternatives: { [] }, exactOptions: { [option] },
            recommendedTarget: option.target,
            replacedModelChoice: replacedModelChoice,
            cancel: { _ in cancels += 1 },
            prepare: { current, _ in
                preparations += 1
                if let preparationError { throw preparationError }
                let package = try await GenerationController.prepareReviewPackage(generation, editor: current,
                    quoteLoader: quoteLoader)
                estimate = package.payload.estimate
                return AgentPreparedGeneration(package: package, generation: generation) {
                    dispatches += 1
                    return .ok("Generated.")
                }
            })
        let approval = service.pendingSpendApproval
        #expect((result.turnDisposition == .suspendTurn) == (approval != nil))
        return (estimate: estimate, preparations: preparations, dispatches: dispatches, cancels: cancels,
            approval: approval)
    }

    @MainActor
    private func pipelineEditor() throws -> (
        editor: EditorViewModel,
        dataRoot: URL,
        package: URL
    ) {
        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("spend-lease-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: package)
        let pipeline = package.appendingPathComponent("pipeline", isDirectory: true)
        try FileManager.default.createDirectory(
            at: pipeline,
            withIntermediateDirectories: true
        )
        try Data("project: spend-lease\nmode: test\n".utf8).write(
            to: pipeline.appendingPathComponent("project.yaml")
        )
        let editor = EditorViewModel()
        editor.projectURL = package
        let workingRoot = try #require(editor.workingRoot)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: workingRoot))
        return (editor, dataRoot, package)
    }

    @MainActor
    private func coreProductionEditor() throws -> (
        editor: EditorViewModel,
        dataRoot: URL,
        package: URL
    ) {
        let package = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("spend-core-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: package)
        let root = try ProjectScaffold.initProject(home: package, name: "Spend core", mode: .generic)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: package)
        try PhaseContractRuntime.initializeWorkflowState(
            dataRoot: root,
            workflow: HostWorkflowKey.core(.current)
        )
        let editor = EditorViewModel()
        editor.projectURL = package
        let workingRoot = try #require(editor.workingRoot)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: workingRoot))
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        for phase in ProductionWorkflowV2.corePhases {
            GatesOperations.approve(&gates, phase: phase)
        }
        try store.save(gates, to: PipelineLayout.gatesFile)
        #expect(editor.declaredPluginName == nil)
        #expect(editor.declaredProductionContract == .current)
        return (editor, dataRoot, package)
    }

    @MainActor
    @Test func everyPaidAgentRenderAsksAtTheDefaultZeroEuroLimit() async throws {
        for limitCents in [nil, 0] as [Int?] {
            let render = try await agentRender(provider: .fal, limitCents: limitCents,
                quoteLoader: quote(usd: 0.02, eur: 0.01))
            #expect(render.approval != nil)
            #expect(render.preparations == 0)
            #expect(render.dispatches == 0)
        }
    }

    @MainActor
    @Test func euroLimitComparesTheEuroQuoteOfTheExactRouteAsTheCardShowsIt() async throws {
        let quotes: [(usd: Double, eur: Double, shown: String, runs: Bool)] = [
            (usd: 1.74, eur: 1.50, shown: "€1.50", runs: true),
            (usd: 2.33, eur: 2.00, shown: "€2.00", runs: true),
            (usd: 2.33, eur: 2.004, shown: "€2.00", runs: true),
            (usd: 2.30, eur: 1.98, shown: "€1.98", runs: true),
            (usd: 2.33, eur: 2.006, shown: "€2.01", runs: false),
            (usd: 2.90, eur: 2.50, shown: "€2.50", runs: false),
        ]
        for quoted in quotes {
            #expect(GenerationPackageReviewView.euro(quoted.eur) == quoted.shown)
            let render = try await agentRender(provider: .fal, limitCents: 200,
                quoteLoader: quote(usd: quoted.usd, eur: quoted.eur))
            #expect(render.estimate?.eurAmount == quoted.eur)
            #expect(render.preparations == 1)
            #expect(render.dispatches == (quoted.runs ? 1 : 0))
            #expect((render.approval == nil) == quoted.runs)
        }
    }

    @MainActor
    @Test func aRequestThatReplacesTheUsersModelAsksBelowTheLimit() async throws {
        let chosen = SpendModelRequirement(modelId: "chosen-model", modelName: "Chosen model", source: "this project",
            unavailableReason: nil, isUserChoice: true)
        let replaced = try await agentRender(provider: .fal, limitCents: 200, replacedModelChoice: chosen,
            quoteLoader: quote(usd: 0.02, eur: 0.01))
        #expect(replaced.dispatches == 0)
        #expect(replaced.approval?.requiresConfirmation == true)
        #expect(replaced.approval?.modelRequirement == chosen)

        let kept = try await agentRender(provider: .fal, limitCents: 200, quoteLoader: quote(usd: 0.02, eur: 0.01))
        #expect(kept.dispatches == 1)
        #expect(kept.approval == nil)
    }

    @MainActor
    @Test func failedPreCheckFallsBackToTheApprovalCard() async throws {
        let unreachable: GenerationBudgetGuard.QuoteLoader = { target, _ in
            throw GenerationPricingFailure(reason: .priceQueryUnavailable, provider: .fal,
                endpoint: target.endpoint, detail: "fal.ai pricing could not be reached.")
        }
        let failures: [ToolError?] = [nil, ToolError("The reference image could not be read.")]
        for failure in failures {
            let render = try await agentRender(provider: .fal, limitCents: 200, preparationError: failure,
                quoteLoader: unreachable)
            #expect(render.estimate == nil)
            #expect(render.preparations == 1)
            #expect(render.approval != nil)
            #expect(render.dispatches == 0)
            #expect(render.cancels == 0)
        }
    }

    @MainActor
    @Test func routeWithoutAVerifiedQuoteAsksWhateverTheLimit() async throws {
        for limitCents in [200, CostGuard.autoApproveCentsRange.upperBound] {
            let render = try await agentRender(provider: .higgsfield, limitCents: limitCents,
                quoteLoader: LiveGenerationPricing.quote)
            #expect(render.estimate == nil)
            #expect(render.preparations == 1)
            #expect(render.approval != nil)
            #expect(render.dispatches == 0)
        }
    }

    @MainActor
    @Test func storedLegacyCreditLimitAutoApprovesNothing() async throws {
        let render = try await agentRender(provider: .fal, limitCents: nil, legacyCredits: 1_000,
            quoteLoader: quote(usd: 0.12, eur: 0.10))
        #expect(render.approval != nil)
        #expect(render.dispatches == 0)
    }

    @Test func providerDiagnosticScopeSurvivesAnEmptyOptionRefresh() {
        let approval = SpendApproval(
            id: "provider-outage",
            recommendedOptionId: "",
            options: [],
            actionLabel: "Generate image",
            providerScope: [.fal, .higgsfield]
        )

        #expect(approval.providerScope == [.fal, .higgsfield])
    }

    @MainActor
    @Test func approvedImageSelectionSeedsTheNextImageApproval() async throws {
        let key = SpendSelectionPreferences.defaultsKey(for: .image)
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let editor = EditorViewModel()
        let service = editor.agentService
        let runway = option(
            modelId: "shared-image-model",
            name: "Shared image model",
            provider: .runway
        )
        let fal = option(
            modelId: "shared-image-model",
            name: "Shared image model",
            provider: .fal
        )
        let first = SpendApproval(
            id: "remember-first-image",
            recommendedOptionId: runway.id,
            options: [runway, fal],
            actionLabel: "Generate image",
            selectionScope: .image
        )
        _ = try service.requestSpendApproval(
            first,
            origin: .direct,
            editor: editor,
            execute: { _, _ in .ok("done") }
        )
        await service.approveSpend(fal)
        await waitUntil { !service.spendApprovalIsRunning }

        let next = SpendApproval(
            id: "remember-next-image",
            recommendedOptionId: runway.id,
            options: [runway, fal],
            actionLabel: "Generate image",
            selectionScope: .image
        )
        _ = try service.requestSpendApproval(
            next,
            origin: .direct,
            editor: editor,
            execute: { _, _ in .ok("unexpected") }
        )

        #expect(service.pendingSpendApproval?.recommendedOptionId == fal.id)
        #expect(service.pendingSpendApproval?.options.first == fal)
        service.declineSpend()
    }

    @MainActor
    @Test func approvalEndsTheTurnAndRunsTheStoredOperationAfterTheClick() async throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        let recommended = option(modelId: "m1", name: "Model One", provider: .fal)
        let selected = option(modelId: "m2", name: "Model Two", provider: .runway)
        let approval = SpendApproval(
            id: "spend-1",
            recommendedOptionId: recommended.id,
            options: [recommended, selected],
            actionLabel: "Generate video"
        )
        var executed: SpendOption?
        let fixture = PendingExecutionFixture()
        let result = try service.requestSpendApproval(
            approval,
            origin: .direct,
            editor: editor,
            execute: { _, option in
                executed = option
                await fixture.wait()
                return .ok("started")
            }
        )

        #expect(result.turnDisposition == .suspendTurn)
        #expect(service.pendingSpendApproval?.id == "spend-1")
        await service.approveSpend(selected)
        #expect(service.pendingSpendApproval == nil)
        #expect(service.currentSpendRun?.id == approval.id)
        #expect(!service.isComposerBlocked)

        await waitUntil { fixture.didStart }
        #expect(executed == selected)
        #expect(service.spendApprovalIsRunning)

        fixture.finish()
        await waitUntil { !service.spendApprovalIsRunning }
        #expect(!service.spendApprovalIsRunning)
    }

    @MainActor
    @Test func pendingApprovalDoesNotLeaseThePipelineDuringHumanWait() throws {
        let fixture = try pipelineEditor()
        defer {
            fixture.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: fixture.package)
        }
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        let approval = SpendApproval(
            id: "human-wait-has-no-lease",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )

        _ = try fixture.editor.agentService.requestSpendApproval(
            approval,
            origin: .direct,
            editor: fixture.editor,
            pipelineScope: SpendPipelineScope(
                dataRoot: fixture.dataRoot,
                phase: nil,
                tool: .generateImage,
                declaredPack: nil,
                declaredProductionContract: nil,
                bindingResolution: .absent
            ),
            execute: { _, _ in .ok("unexpected") }
        )

        #expect(
            fixture.editor.pipelinePhaseRunCoordinator.runningPhase(
                projectRoot: fixture.dataRoot
            ) == nil
        )
        let mutation = fixture.editor.pipelinePhaseRunCoordinator.beginMutation(
            projectRoot: fixture.dataRoot,
            label: "Rewind brief"
        )
        #expect(mutation != nil)
        fixture.editor.pipelinePhaseRunCoordinator.endMutation(
            projectRoot: fixture.dataRoot,
            id: try #require(mutation)
        )
        fixture.editor.agentService.declineSpend()
    }

    @MainActor
    @Test func pipelineSpendApprovalFailsClosedWithoutAnExecutionScope() throws {
        let fixture = try pipelineEditor()
        defer {
            fixture.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: fixture.package)
        }
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )

        #expect(throws: ToolError.self) {
            try fixture.editor.agentService.requestSpendApproval(
                SpendApproval(
                    id: "missing-pipeline-spend-scope",
                    recommendedOptionId: selected.id,
                    options: [selected],
                    actionLabel: "Generate image"
                ),
                origin: .direct,
                editor: fixture.editor,
                execute: { _, _ in .ok("unexpected") }
            )
        }
        #expect(fixture.editor.agentService.pendingSpendApproval == nil)
    }

    @MainActor
    @Test func approvedSpendExcludesConcurrentRewindAndPhaseRunUntilSettlement() async throws {
        let fixture = try pipelineEditor()
        defer {
            fixture.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: fixture.package)
        }
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        let approval = SpendApproval(
            id: "approved-spend-lease",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )
        let execution = PendingExecutionFixture()
        _ = try fixture.editor.agentService.requestSpendApproval(
            approval,
            origin: .direct,
            editor: fixture.editor,
            pipelineScope: SpendPipelineScope(
                dataRoot: fixture.dataRoot,
                phase: nil,
                tool: .generateImage,
                declaredPack: nil,
                declaredProductionContract: nil,
                bindingResolution: .absent
            ),
            execute: { _, _ in
                await execution.wait()
                return .ok("rendered")
            }
        )

        await fixture.editor.agentService.approveSpend(selected)
        await waitUntil { execution.didStart }
        #expect(
            fixture.editor.pipelinePhaseRunCoordinator.runningPhase(
                projectRoot: fixture.dataRoot
            ) == "Generate image"
        )

        let phaseOutcome = await fixture.editor.pipelinePhaseRunCoordinator.run(
            projectRoot: fixture.dataRoot,
            phase: "render",
            sourceFilename: nil,
            runner: { _ in },
            progressRunner: nil,
            state: fixture.editor.pipelinePhaseExecution
        )
        #expect(phaseOutcome == .refused(activePhase: "Generate image"))

        do {
            _ = try ToolExecutor(editor: fixture.editor).rewindTool(
                fixture.editor,
                [
                    "project_dir": fixture.dataRoot.path,
                    "target_phase": "brief",
                    "change": "Show more of the stage.",
                    "reason": "The dancers are out of frame.",
                ]
            )
            Issue.record("Rewind started during an approved paid operation")
        } catch let error as ToolError {
            #expect(error.message.contains("Generate image"))
        }

        execution.finish()
        await waitUntil { !fixture.editor.agentService.spendApprovalIsRunning }
        #expect(
            fixture.editor.pipelinePhaseRunCoordinator.runningPhase(
                projectRoot: fixture.dataRoot
            ) == nil
        )
    }

    @MainActor
    @Test func approvalConflictFailsBeforeCallingTheProvider() async throws {
        let fixture = try pipelineEditor()
        defer {
            fixture.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: fixture.package)
        }
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        let approval = SpendApproval(
            id: "spend-conflict-before-provider",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )
        var providerWasCalled = false
        _ = try fixture.editor.agentService.requestSpendApproval(
            approval,
            origin: .direct,
            editor: fixture.editor,
            pipelineScope: SpendPipelineScope(
                dataRoot: fixture.dataRoot,
                phase: nil,
                tool: .generateImage,
                declaredPack: nil,
                declaredProductionContract: nil,
                bindingResolution: .absent
            ),
            execute: { _, _ in
                providerWasCalled = true
                return .ok("unexpected")
            }
        )
        let conflictingMutation = try #require(
            fixture.editor.pipelinePhaseRunCoordinator.beginMutation(
                projectRoot: fixture.dataRoot,
                label: "Rewind brief"
            )
        )

        await fixture.editor.agentService.approveSpend(selected)

        #expect(!providerWasCalled)
        #expect(fixture.editor.agentService.pendingSpendApproval?.id == approval.id)
        #expect(!fixture.editor.agentService.spendApprovalIsRunning)
        #expect(
            fixture.editor.agentService.spendApprovalError?.contains("Rewind brief") == true
        )
        fixture.editor.pipelinePhaseRunCoordinator.endMutation(
            projectRoot: fixture.dataRoot,
            id: conflictingMutation
        )
        fixture.editor.agentService.declineSpend()
    }

    @MainActor
    @Test func changedPipelineBindingFailsBeforeCallingTheProvider() async throws {
        let fixture = try pipelineEditor()
        defer {
            fixture.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: fixture.package)
        }
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        var providerWasCalled = false
        _ = try fixture.editor.agentService.requestSpendApproval(
            SpendApproval(
                id: "spend-binding-change",
                recommendedOptionId: selected.id,
                options: [selected],
                actionLabel: "Generate image"
            ),
            origin: .direct,
            editor: fixture.editor,
            pipelineScope: SpendPipelineScope(
                dataRoot: fixture.dataRoot,
                phase: nil,
                tool: .generateImage,
                declaredPack: nil,
                declaredProductionContract: nil,
                bindingResolution: .absent
            ),
            execute: { _, _ in
                providerWasCalled = true
                return .ok("unexpected")
            }
        )
        try ProjectPluginSettings.setActivePlugin(
            "musicvideo",
            projectURL: try #require(fixture.editor.workingRoot)
        )

        await fixture.editor.agentService.approveSpend(selected)

        #expect(!providerWasCalled)
        #expect(fixture.editor.agentService.pendingSpendApproval != nil)
        #expect(
            fixture.editor.agentService.spendApprovalError?
                .contains("format binding changed") == true
        )
        fixture.editor.agentService.declineSpend()
    }

    @MainActor
    @Test func approvedSpendStartsInACoreProductionProject() async throws {
        let fixture = try coreProductionEditor()
        defer {
            fixture.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: fixture.package)
        }
        let scope = try #require(
            try ToolExecutor(editor: fixture.editor).spendPipelineScope(
                tool: .generateImage,
                editor: fixture.editor
            )
        )
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        var providerWasCalled = false
        _ = try fixture.editor.agentService.requestSpendApproval(
            SpendApproval(
                id: "core-production-spend",
                recommendedOptionId: selected.id,
                options: [selected],
                actionLabel: "Generate image"
            ),
            origin: .direct,
            editor: fixture.editor,
            pipelineScope: scope,
            execute: { _, _ in
                providerWasCalled = true
                return .ok("rendered")
            }
        )

        await fixture.editor.agentService.approveSpend(selected)

        #expect(fixture.editor.agentService.spendApprovalError == nil)
        #expect(fixture.editor.agentService.pendingSpendApproval == nil)
        await waitUntil { providerWasCalled }
        #expect(providerWasCalled)
        await waitUntil { !fixture.editor.agentService.spendApprovalIsRunning }
    }

    @MainActor
    @Test func changedCoreProductionContractFailsBeforeCallingTheProvider() async throws {
        let fixture = try coreProductionEditor()
        defer {
            fixture.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: fixture.package)
        }
        let scope = try #require(
            try ToolExecutor(editor: fixture.editor).spendPipelineScope(
                tool: .generateImage,
                editor: fixture.editor
            )
        )
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        var providerWasCalled = false
        _ = try fixture.editor.agentService.requestSpendApproval(
            SpendApproval(
                id: "core-production-contract-change",
                recommendedOptionId: selected.id,
                options: [selected],
                actionLabel: "Generate image"
            ),
            origin: .direct,
            editor: fixture.editor,
            pipelineScope: scope,
            execute: { _, _ in
                providerWasCalled = true
                return .ok("unexpected")
            }
        )
        try ProjectPluginSettings.setProductionContract(
            nil,
            projectURL: try #require(fixture.editor.workingRoot)
        )

        await fixture.editor.agentService.approveSpend(selected)

        #expect(!providerWasCalled)
        #expect(fixture.editor.agentService.pendingSpendApproval != nil)
        #expect(
            fixture.editor.agentService.spendApprovalError?
                .contains("format binding changed") == true
        )
        fixture.editor.agentService.declineSpend()
    }

    @MainActor
    @Test func productionUpgradeDuringApprovalFailsBeforeCallingTheProvider() async throws {
        let package = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("spend-upgrade-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: package)
        _ = try ProjectScaffold.initProject(home: package, name: "Spend upgrade", mode: .generic)
        let editor = EditorViewModel()
        editor.projectURL = package
        defer {
            editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: package)
        }
        let home = try #require(editor.workingRoot)
        let key = try #require(editor.openWorkingCopyKey)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        #expect(editor.declaredProductionContract == nil)
        let scope = try #require(
            try ToolExecutor(editor: editor).spendPipelineScope(tool: .generateImage, editor: editor)
        )
        #expect(scope.declaredProductionContract == nil)
        let selected = option(modelId: "m1", name: "Model One", provider: .fal)
        var providerWasCalled = false
        _ = try editor.agentService.requestSpendApproval(
            SpendApproval(
                id: "production-upgrade-during-approval",
                recommendedOptionId: selected.id,
                options: [selected],
                actionLabel: "Generate image"
            ),
            origin: .direct,
            editor: editor,
            pipelineScope: scope,
            execute: { _, _ in
                providerWasCalled = true
                return .ok("unexpected")
            }
        )
        let coordinator = editor.pipelinePhaseRunCoordinator
        let lease = try #require(coordinator.beginMutation(projectRoot: dataRoot, label: "Production workflow upgrade"))
        var leaseHeld = true
        defer { if leaseHeld { coordinator.endMutation(projectRoot: dataRoot, id: lease) } }
        let intent = try ProductionWorkflowRecoveryMigration.preview(projectURL: package, sourceRoot: home,
            source: .core, target: .core)
        try ProjectPackMigration.migrateCoreWorkingCopy(projectURL: package, workingCopyKey: key, intent: intent)
        try editor.reloadProductionWorkflowDeclaration(ownedMutation: lease)
        coordinator.endMutation(projectRoot: dataRoot, id: lease)
        leaseHeld = false
        #expect(editor.declaredProductionContract == .current)
        #expect(try ProjectPackGate.captureMutationDeclaration(projectURL: home).productionContract == .current)
        #expect(DataRootResolver.dataRoot(of: home) == dataRoot)

        await editor.agentService.approveSpend(selected)

        #expect(!providerWasCalled)
        #expect(editor.agentService.pendingSpendApproval != nil)
        #expect(
            editor.agentService.spendApprovalError
                == "The project format changed while approval was open. Review the request and try again."
        )
        editor.agentService.declineSpend()
    }

    @MainActor
    @Test func providerStatusConfirmsOnlyTheRunningSpend() async throws {
        let editor = EditorViewModel()
        let service = AgentService(
            backend: .claudeCode,
            refreshBackendStatusOnInit: false
        )
        service.editor = editor
        service.newChat()
        service.isStreaming = true
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: try #require(service.currentSessionId),
            runtimeGenerationID: UUID()
        )
        let selected = option(modelId: "m1", name: "Model One", provider: .fal)
        let approval = SpendApproval(
            id: "provider-status",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate video"
        )
        _ = try service.requestSpendApproval(
            approval,
            origin: origin,
            editor: editor,
            execute: { _, _ in
                #expect(service.currentSpendRun?.providerConfirmedAt == nil)
                service.recordSpendProviderStatus(runToken: UUID())
                #expect(service.currentSpendRun?.providerConfirmedAt == nil)
                await Task { ProviderStatusSignal.confirmRunning() }.value
                for _ in 0..<1_000 where service.currentSpendRun?.providerConfirmedAt == nil {
                    await Task.yield()
                }
                #expect(service.currentSpendRun?.providerConfirmedAt != nil)
                return .ok("rendered")
            }
        )

        await service.approveSpend(selected)
        await waitUntil { service.currentSpendRun == nil }
        ProviderStatusSignal.confirmRunning()
        #expect(service.currentSpendRun == nil)
    }

    @MainActor
    @Test func embeddedApprovalKeepsItsResumeOwner() async throws {
        let editor = EditorViewModel()
        let service = AgentService(
            backend: .claudeCode,
            refreshBackendStatusOnInit: false
        )
        service.editor = editor
        service.newChat()
        let unavailable = ClaudeCodeLocator.Status(
            executableURL: nil,
            version: nil,
            isAuthenticated: false
        )
        NotificationCenter.default.post(
            name: .claudeCodeStatusChanged,
            object: unavailable
        )
        #expect(!service.canStream)
        service.isStreaming = true
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: try #require(service.currentSessionId),
            runtimeGenerationID: UUID()
        )
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        let approval = SpendApproval(
            id: "owned-spend",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )
        _ = try service.requestSpendApproval(
            approval,
            origin: origin,
            editor: editor,
            execute: { _, _ in .ok("rendered") }
        )

        await service.approveSpend(selected)
        await waitUntil { service.hasPendingHostFollowUp }

        #expect(service.pendingSpendApproval == nil)
        #expect(service.hasPendingHostFollowUp)
        #expect(service.isComposerBlocked)

        NotificationCenter.default.post(
            name: .claudeCodeStatusChanged,
            object: unavailable
        )
        service.isStreaming = false
        #expect(!service.resumePendingSpendFollowUp())
        #expect(service.hasPendingHostFollowUp)
        #expect(service.toolCallBlockReason(
            tool: .generateImage,
            args: [:],
            origin: origin
        )?.contains("suspended at a host decision") == true)
        guard case .authenticationRequired? = service.streamError else {
            Issue.record("Expected the unavailable backend to remain visible before retry")
            return
        }
    }

    @MainActor
    @Test func approvedEmbeddedImageResumesExactlyOnceWhenTheSuspendedTurnEnds() async throws {
        let editor = EditorViewModel()
        let followUp = HostFollowUpFixture()
        let service = AgentService(
            backend: .claudeCode,
            refreshBackendStatusOnInit: false,
            embeddedHostFollowUpSender: followUp.send
        )
        service.editor = editor
        service.newChat()
        NotificationCenter.default.post(
            name: .claudeCodeStatusChanged,
            object: ClaudeCodeLocator.Status(
                executableURL: URL(fileURLWithPath: "/usr/bin/true"),
                version: "test",
                isAuthenticated: true
            )
        )
        let sessionID = try #require(service.currentSessionId)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: sessionID,
            runtimeGenerationID: UUID()
        )
        let selected = option(
            modelId: "fal-ai/nano-banana-pro/edit",
            name: "Nano Banana Pro (edit)",
            provider: .fal
        )
        service.messages = [AgentMessage(role: .user, blocks: [
            .toolResult(
                toolUseId: "lighting-anchor",
                content: [.text("The spend approval card is open. End this turn and wait for the host result; do not retry this tool call.")],
                isError: false
            ),
        ])]
        service.isStreaming = true
        _ = try service.requestSpendApproval(
            SpendApproval(
                id: "resume-image-once",
                recommendedOptionId: selected.id,
                options: [selected],
                actionLabel: "Generate image"
            ),
            origin: origin,
            editor: editor,
            execute: { _, _ in .ok("Lighting anchor rendered.") }
        )

        await service.approveSpend(selected)
        await waitUntil { service.hasPendingHostFollowUp }
        #expect(followUp.sent.isEmpty)

        service.isStreaming = false
        await waitUntil { followUp.sent.count == 1 }
        #expect(followUp.sent[0].contains("Lighting anchor rendered."))
        #expect(!service.hasPendingHostFollowUp)
        #expect(service.toolCallBlockReason(
            tool: .copyProjectFile,
            args: [:],
            origin: origin
        ) == nil)
        #expect(!service.resumePendingSpendFollowUp())
        #expect(followUp.sent.count == 1)
    }

    @MainActor
    @Test func approvedImageReplacesTheSuspendedResultWithVisibleMedia() async throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        service.newChat()
        let chatSessionID = try #require(service.currentSessionId)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: chatSessionID,
            runtimeGenerationID: UUID()
        )
        let selected = option(
            modelId: "fal-ai/nano-banana-pro/edit",
            name: "Nano Banana Pro (edit)",
            provider: .fal
        )
        let approval = SpendApproval(
            id: "visible-result",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )
        let suspended = "The spend approval card is open. End this turn and wait for the host result; do not retry this tool call."
        service.messages = [
            AgentMessage(role: .assistant, blocks: [
                .toolUse(id: "image-tool", name: ToolName.generateImage.rawValue, inputJSON: "{}")
            ]),
            AgentMessage(role: .user, blocks: [
                .toolResult(toolUseId: "image-tool", content: [.text(suspended)], isError: false)
            ]),
        ]
        service.isStreaming = true
        _ = try service.requestSpendApproval(
            approval,
            origin: origin,
            editor: editor,
            execute: { _, _ in
                ToolResult(
                    content: [
                        .text("Generation completed. Asset ID: image-1."),
                        .image(base64: "aW1hZ2U=", mediaType: "image/png"),
                    ],
                    isError: false
                )
            }
        )

        await service.approveSpend(selected)
        await waitUntil { !service.spendApprovalIsRunning }

        let resultContent = service.messages
            .flatMap(\.blocks)
            .compactMap { block -> [ToolResult.Block]? in
                guard case .toolResult(let id, let content, _) = block,
                      id == "image-tool" else { return nil }
                return content
            }
            .first
        #expect(resultContent?.contains(where: {
            guard case .image(let base64, let mediaType) = $0 else { return false }
            return base64 == "aW1hZ2U=" && mediaType == "image/png"
        }) == true)
    }

    @MainActor
    @Test func workingCopyFailurePreservesAndRetryStartsExactEmbeddedFollowUp() async throws {
        let editor = EditorViewModel()
        let fixture = HostFollowUpFixture()
        fixture.readinessError = .upstream("The project working copy is unavailable.")
        let service = AgentService(
            backend: .claudeCode,
            refreshBackendStatusOnInit: false,
            hostFollowUpReadinessOverride: { fixture.readinessError },
            embeddedHostFollowUpSender: fixture.send
        )
        service.editor = editor
        service.newChat()
        NotificationCenter.default.post(
            name: .claudeCodeStatusChanged,
            object: ClaudeCodeLocator.Status(
                executableURL: URL(fileURLWithPath: "/usr/bin/true"),
                version: "test",
                isAuthenticated: true
            )
        )
        let sessionID = try #require(service.currentSessionId)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: sessionID,
            runtimeGenerationID: UUID()
        )
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        let approval = SpendApproval(
            id: "working-copy-retry",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )
        service.messages = [AgentMessage(role: .user, blocks: [
            .toolResult(
                toolUseId: "working-copy-image",
                content: [.text("The spend approval card is open. End this turn and wait for the host result; do not retry this tool call.")],
                isError: false
            ),
        ])]
        service.isStreaming = true
        _ = try service.requestSpendApproval(
            approval,
            origin: origin,
            editor: editor,
            execute: { _, _ in .ok("rendered") }
        )

        await service.approveSpend(selected)
        await waitUntil { service.hasPendingHostFollowUp }
        service.isStreaming = false
        #expect(!service.resumePendingSpendFollowUp())
        #expect(service.hasPendingHostFollowUp)
        #expect(fixture.sent.isEmpty)
        #expect(service.streamError?.errorDescription?.contains("working copy") == true)

        fixture.readinessError = nil
        service.retryPendingHostFollowUp()
        #expect(!service.hasPendingHostFollowUp)
        #expect(fixture.sent.count == 1)
        #expect(fixture.sent[0].contains("Host generation result: rendered"))
        #expect(service.currentSessionId == sessionID)
    }

    @MainActor
    @Test func completedImageReturnsToItsOriginatingChatAfterTabSwitch() async throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        service.newChat()
        let originSessionID = try #require(service.currentSessionId)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: originSessionID,
            runtimeGenerationID: UUID()
        )
        let selected = option(
            modelId: "fal-ai/nano-banana-pro/edit",
            name: "Nano Banana Pro (edit)",
            provider: .fal
        )
        let approval = SpendApproval(
            id: "tab-switch-result",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )
        service.messages = [AgentMessage(role: .user, blocks: [
            .toolResult(
                toolUseId: "image-tool",
                content: [.text("The spend approval card is open. End this turn and wait for the host result; do not retry this tool call.")],
                isError: false
            ),
        ])]
        let fixture = PendingExecutionFixture()
        _ = try service.requestSpendApproval(
            approval,
            origin: origin,
            editor: editor,
            execute: { _, _ in
                await fixture.wait()
                return ToolResult(
                    content: [
                        .text("Generation completed. Asset ID: switched-image."),
                        .image(base64: "c3dpdGNoZWQ=", mediaType: "image/png"),
                    ],
                    isError: false
                )
            }
        )

        await service.approveSpend(selected)
        #expect(service.spendApprovalIsRunning)
        await waitUntil { fixture.didStart }
        service.newChat()
        let newSessionID = try #require(service.currentSessionId)
        #expect(newSessionID != originSessionID)
        #expect(service.currentSpendRun == nil)
        #expect(!service.isComposerBlocked)

        fixture.finish()
        await waitUntil { !service.spendApprovalIsRunning }

        #expect(service.currentSessionId == newSessionID)
        #expect(!service.hasPendingHostFollowUp)

        let originSession = try #require(
            service.sessions.first(where: { $0.id == originSessionID })
        )
        #expect(originSession.messages.flatMap(\.blocks).contains { block in
            guard case .toolResult(_, let content, _) = block else { return false }
            return content.contains {
                guard case .image(let base64, _) = $0 else { return false }
                return base64 == "c3dpdGNoZWQ="
            }
        })

        service.selectSession(originSessionID)
        #expect(service.currentSessionId == originSessionID)
        #expect(service.hasPendingHostFollowUp)
    }

    @MainActor
    @Test func runningGenerationCanBeCancelledAndSettlesExactlyOnce() async throws {
        let fixture = try pipelineEditor()
        defer {
            fixture.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: fixture.package)
        }
        let editor = fixture.editor
        let service = editor.agentService
        service.newChat()
        let sessionID = try #require(service.currentSessionId)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: sessionID,
            runtimeGenerationID: UUID()
        )
        let selected = option(
            modelId: "fal-ai/nano-banana-pro/edit",
            name: "Nano Banana Pro (edit)",
            provider: .fal
        )
        let approval = SpendApproval(
            id: "cancel-running-spend",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )
        service.messages = [AgentMessage(role: .user, blocks: [
            .toolResult(
                toolUseId: "cancelled-image",
                content: [.text("The spend approval card is open. End this turn and wait for the host result; do not retry this tool call.")],
                isError: false
            ),
        ])]
        service.isStreaming = true
        var didStart = false
        var cancellationCount = 0
        _ = try service.requestSpendApproval(
            approval,
            origin: origin,
            editor: editor,
            pipelineScope: SpendPipelineScope(
                dataRoot: fixture.dataRoot,
                phase: nil,
                tool: .generateImage,
                declaredPack: nil,
                declaredProductionContract: nil,
                bindingResolution: .absent
            ),
            cancel: { _ in cancellationCount += 1 },
            execute: { _, _ in
                didStart = true
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return .ok("unexpected")
            }
        )

        await service.approveSpend(selected)
        await waitUntil { didStart }
        #expect(service.currentSpendRun?.cancellationRequested == false)

        service.cancelRunningSpend()
        service.cancelRunningSpend()
        #expect(service.currentSpendRun?.cancellationRequested == true)
        await waitUntil { !service.spendApprovalIsRunning }

        #expect(cancellationCount == 1)
        #expect(service.hasPendingHostFollowUp)
        #expect(
            editor.pipelinePhaseRunCoordinator.runningPhase(
                projectRoot: fixture.dataRoot
            ) == nil
        )
        let results = service.messages.flatMap(\.blocks).compactMap { block -> ([ToolResult.Block], Bool)? in
            guard case .toolResult(let id, let content, let isError) = block,
                  id == "cancelled-image" else { return nil }
            return (content, isError)
        }
        #expect(results.count == 1)
        #expect(results.first?.1 == true)
        let cancelledContent = try #require(results.first?.0)
        #expect(cancelledContent.contains { block in
            guard case .text(let text) = block else { return false }
            return text == "Generation cancelled."
        })
    }

    @MainActor
    @Test func completedSpendFollowUpsRemainOwnedByEachInactiveChat() async throws {
        let editor = EditorViewModel()
        let followUps = HostFollowUpFixture()
        let service = AgentService(
            backend: .claudeCode,
            refreshBackendStatusOnInit: false,
            embeddedHostFollowUpSender: followUps.send
        )
        service.editor = editor
        service.newChat()
        NotificationCenter.default.post(
            name: .claudeCodeStatusChanged,
            object: ClaudeCodeLocator.Status(
                executableURL: URL(fileURLWithPath: "/usr/bin/true"),
                version: "test",
                isAuthenticated: true
            )
        )

        let firstSessionID = try #require(service.currentSessionId)
        let firstOrigin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: firstSessionID,
            runtimeGenerationID: UUID()
        )
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        let suspensionText = "The spend approval card is open. End this turn and wait for the host result; do not retry this tool call."
        service.messages = [AgentMessage(role: .user, blocks: [
            .toolResult(
                toolUseId: "first-image",
                content: [.text(suspensionText)],
                isError: false
            ),
        ])]
        let firstExecution = PendingExecutionFixture()
        _ = try service.requestSpendApproval(
            SpendApproval(
                id: "first-inactive-chat",
                recommendedOptionId: selected.id,
                options: [selected],
                actionLabel: "Generate first image"
            ),
            origin: firstOrigin,
            editor: editor,
            execute: { _, _ in
                await firstExecution.wait()
                return .ok("first chat result")
            }
        )

        await service.approveSpend(selected)
        await waitUntil { firstExecution.didStart }
        service.newChat()
        let secondSessionID = try #require(service.currentSessionId)
        firstExecution.finish()
        await waitUntil { !service.spendApprovalIsRunning }

        let secondOrigin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: secondSessionID,
            runtimeGenerationID: UUID()
        )
        service.messages = [AgentMessage(role: .user, blocks: [
            .toolResult(
                toolUseId: "second-image",
                content: [.text(suspensionText)],
                isError: false
            ),
        ])]
        let secondExecution = PendingExecutionFixture()
        _ = try service.requestSpendApproval(
            SpendApproval(
                id: "second-inactive-chat",
                recommendedOptionId: selected.id,
                options: [selected],
                actionLabel: "Generate second image"
            ),
            origin: secondOrigin,
            editor: editor,
            execute: { _, _ in
                await secondExecution.wait()
                return .ok("second chat result")
            }
        )

        await service.approveSpend(selected)
        await waitUntil { secondExecution.didStart }
        service.newChat()
        let inactiveSessionID = try #require(service.currentSessionId)
        secondExecution.finish()
        await waitUntil { !service.spendApprovalIsRunning }

        #expect(service.currentSessionId == inactiveSessionID)
        #expect(!service.hasPendingHostFollowUp)
        #expect(followUps.sent.isEmpty)

        service.selectSession(firstSessionID)
        await waitUntil { followUps.sent.count == 1 }
        let firstFollowUp = try #require(followUps.sent.first)
        #expect(firstFollowUp.contains("Host generation result: first chat result"))
        #expect(!firstFollowUp.contains("second chat result"))
        #expect(!service.hasPendingHostFollowUp)

        service.selectSession(secondSessionID)
        await waitUntil { followUps.sent.count == 2 }
        let secondFollowUp = try #require(followUps.sent.dropFirst().first)
        #expect(secondFollowUp.contains("Host generation result: second chat result"))
        #expect(!secondFollowUp.contains("first chat result"))
        #expect(!service.hasPendingHostFollowUp)
    }

    @MainActor
    @Test func declineCancelsTheStoredOperationAndClears() throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        let selected = option(modelId: "m1", name: "Model One", provider: .fal)
        let approval = SpendApproval(
            id: "spend-2",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )
        var cancelled = false
        _ = try service.requestSpendApproval(
            approval,
            origin: .direct,
            editor: editor,
            cancel: { _ in cancelled = true },
            execute: { _, _ in .ok("unexpected") }
        )
        service.declineSpend()
        #expect(cancelled)
        #expect(service.pendingSpendApproval == nil)
    }

    @MainActor
    @Test func embeddedTurnCannotRetryWhileItsHostApprovalIsOpen() throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        service.newChat()
        let chatSessionID = try #require(service.currentSessionId)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: chatSessionID,
            runtimeGenerationID: UUID()
        )
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        let approval = SpendApproval(
            id: "embedded-spend",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )
        service.messages = [AgentMessage(role: .user, blocks: [
            .toolResult(
                toolUseId: "pending-image",
                content: [.text("The spend approval card is open. End this turn and wait for the host result; do not retry this tool call.")],
                isError: false
            ),
        ])]
        var executed = false
        let result = try service.requestSpendApproval(
            approval,
            origin: origin,
            editor: editor,
            execute: { _, _ in
                executed = true
                return .ok("unexpected")
            }
        )

        #expect(result.turnDisposition == .suspendTurn)
        let blockReason = service.toolCallBlockReason(
            tool: .generateImage,
            args: [:],
            origin: origin
        )
        #expect(blockReason?.contains("suspended at a host decision") == true)
        #expect(!executed)

        service.cancel()
        #expect(service.pendingSpendApproval == nil)
        #expect(service.toolCallBlockReason(
            tool: .generateImage,
            args: [:],
            origin: origin
        ) == nil)
        #expect(service.messages.flatMap(\.blocks).contains { block in
            guard case .toolResult(let id, _, let isError) = block else { return false }
            return id == "pending-image" && isError
        })
    }

    @MainActor
    @Test func approvedOperationFailureIsTerminalAndCannotLeaveAStaleCard() async throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        let approval = SpendApproval(
            id: "failed-spend",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )
        var released = false
        _ = try service.requestSpendApproval(
            approval,
            origin: .direct,
            editor: editor,
            cancel: { _ in released = true },
            execute: { _, _ in throw ToolError("preflight failed") }
        )

        await service.approveSpend(selected)
        await waitUntil { !service.spendApprovalIsRunning }

        #expect(released)
        #expect(service.pendingSpendApproval == nil)
        #expect(!service.spendApprovalIsRunning)
    }

    @MainActor
    @Test func pendingApprovalCanRefreshItsProviderAndModelOptions() throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        let initial = option(modelId: "m1", name: "Model One", provider: .fal)
        let discovered = option(modelId: "m2", name: "Model Two", provider: .higgsfield)
        let approval = SpendApproval(
            id: "refreshable-spend",
            recommendedOptionId: initial.id,
            options: [initial],
            actionLabel: "Generate image"
        )
        let fixture = RefreshableApprovalFixture(
            approval: approval,
            initial: initial,
            discovered: discovered
        )

        _ = try service.requestSpendApproval(
            approval,
            origin: .direct,
            editor: editor,
            refresh: fixture.currentApproval,
            execute: { _, _ in .ok("started") }
        )
        fixture.includeDiscovered = true
        service.refreshSpendApproval()

        #expect(service.pendingSpendApproval?.options == [initial, discovered])
        service.declineSpend()
    }

    @MainActor
    @Test func gateApprovalBlocksSpendWithoutAddingOrReplacingACard() throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        _ = try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil))
        let selected = option(modelId: "m1", name: "Model One", provider: .fal)
        let approval = SpendApproval(
            id: "blocked-by-gate",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )

        #expect(throws: ToolError.self) {
            try service.requestSpendApproval(
                approval,
                origin: .direct,
                editor: editor,
                execute: { _, _ in .ok("unexpected") }
            )
        }
        #expect(service.pendingSpendApproval == nil)
        #expect(service.pendingGateApproval?.phase == "brief")
    }

    @MainActor
    @Test func dialogBlocksSpendWithoutAddingOrReplacingACard() throws {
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
        let selected = option(modelId: "m1", name: "Model One", provider: .fal)
        let approval = SpendApproval(
            id: "blocked-by-dialog",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )

        #expect(throws: ToolError.self) {
            try service.requestSpendApproval(
                approval,
                origin: .direct,
                editor: editor,
                execute: { _, _ in .ok("unexpected") }
            )
        }
        #expect(service.pendingSpendApproval == nil)
        #expect(service.pendingDialog?.id == dialog.id)
    }

    @MainActor
    @Test func secondSpendAndGateCannotReplacePendingSpend() throws {
        let editor = EditorViewModel()
        let service = editor.agentService
        let selected = option(modelId: "m1", name: "Model One", provider: .fal)
        let first = SpendApproval(
            id: "first-spend",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )
        let second = SpendApproval(
            id: "second-spend",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )

        _ = try service.requestSpendApproval(
            first,
            origin: .direct,
            editor: editor,
            execute: { _, _ in .ok("started") }
        )
        #expect(throws: ToolError.self) {
            try service.requestSpendApproval(
                second,
                origin: .direct,
                editor: editor,
                execute: { _, _ in .ok("unexpected") }
            )
        }
        #expect(service.pendingSpendApproval?.id == first.id)
        #expect(throws: ToolError.self) {
            try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil))
        }
        #expect(service.pendingSpendApproval?.id == first.id)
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
        #expect(service.pendingSpendApproval?.id == first.id)

        service.declineSpend()
    }

    @MainActor
    @Test func pendingSpendOperationDoesNotRetainItsEditor() async throws {
        var editor: EditorViewModel? = EditorViewModel()
        weak var weakEditor = editor
        let service = try #require(editor?.agentService)
        let selected = option(
            modelId: "m1",
            name: "Model One",
            provider: .fal
        )
        let approval = SpendApproval(
            id: "weak-editor",
            recommendedOptionId: selected.id,
            options: [selected],
            actionLabel: "Generate image"
        )

        _ = try service.requestSpendApproval(
            approval,
            origin: .direct,
            editor: try #require(editor),
            execute: { editor, _ in
                _ = editor.timeline
                return .ok("unexpected")
            }
        )

        editor = nil
        #expect(weakEditor == nil)
        await service.approveSpend(selected)
        await waitUntil { !service.spendApprovalIsRunning }
        #expect(service.pendingSpendApproval == nil)
    }
}
