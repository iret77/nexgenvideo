import Foundation
import NexGenEngine

/// The user's final word on paid agent renders: only a verified euro quote within their limit skips the card.
enum CostGuard {
    /// Euro cents. A new key on purpose: the former credits limit is not carried over, so it starts at €0.
    static let autoApproveKey = "agentAutoApproveEuroCents"
    static let autoApproveCentsRange = 0...2_000
    static let autoApproveCentsStep = 50

    static func autoApproveLimitCents(defaults: UserDefaults = .standard) -> Int {
        max(0, defaults.integer(forKey: autoApproveKey))
    }

    /// Compares the reviewed live quote of the exact route in the whole cents the approval card shows.
    static func needsApproval(estimate: GenerationMoney?, limitCents: Int) -> Bool {
        guard limitCents > 0, let estimate, estimate.eurAmount >= 0,
              let quoted = EuroCents.displayed(estimate.eurAmount) else { return true }
        return quoted > limitCents
    }
}

/// Whole euro cents exactly as the approval card displays an amount.
enum EuroCents {
    static func displayed(_ amount: Double) -> Int? {
        guard amount.isFinite else { return nil }
        return Int(exactly: (amount * 100).rounded(.toNearestOrEven))
    }
}

struct SpendModelCandidate: Sendable {
    let modelId: String
    let modelName: String
}

enum SpendOptionBuilder {
    @MainActor
    static func options(
        candidates: [SpendModelCandidate],
        isModelAvailable: (String) -> Bool,
        runnableBindings: (String) -> [ProviderBinding]
    ) -> [SpendOption] {
        candidates
            .filter { isModelAvailable($0.modelId) }
            .flatMap { candidate in
                runnableBindings(candidate.modelId).map { binding in
                    SpendOption(
                        modelId: candidate.modelId,
                        modelName: candidate.modelName,
                        target: ResolvedGenerationTarget(
                            modelId: candidate.modelId,
                            provider: binding.provider,
                            endpoint: binding.providerRef,
                            binding: binding
                        ),
                        requiresCatalogAvailability: true
                    )
                }
            }
    }

    static func recommended(
        from options: [SpendOption],
        currentModelId: String,
        defaultTarget: ResolvedGenerationTarget
    ) -> SpendOption? {
        options.first {
            $0.modelId == currentModelId && $0.target == defaultTarget
        } ?? options.first { $0.modelId == currentModelId }
    }

    /// Never falls back to another model: without a runnable required model the user chooses.
    static func recommended(
        from options: [SpendOption],
        requiredModelId: String?,
        defaultTarget: ResolvedGenerationTarget
    ) -> SpendOption? {
        guard let requiredModelId else { return nil }
        return options.first {
            $0.modelId == requiredModelId && $0.target == defaultTarget
        } ?? options.first { $0.modelId == requiredModelId }
    }
}

/// A model fixed by project truth (e.g. a brief route). Other models are a one-time change the user makes.
struct SpendModelRequirement: Equatable, Sendable, Codable {
    let modelId: String?
    let modelName: String
    let source: String
    let unavailableReason: String?
    /// The user's own choice for the project or this once, not a brief route.
    var isUserChoice = false

    func isModelChange(_ option: SpendOption) -> Bool {
        option.modelId != modelId
    }
}

/// What a tool knows about its required model; the approval derives availability per refresh.
struct SpendModelRequirementInput {
    let modelId: String?
    let modelName: String
    let source: String
    let unavailableReason: @MainActor () -> String
    let diagnostics: @MainActor () -> String
}

/// One exact model/provider combination the user can approve and dispatch unchanged.
struct SpendOption: Identifiable, Equatable, Sendable, Codable {
    let modelId: String
    let modelName: String
    let target: ResolvedGenerationTarget
    /// Provider workflow tools use the same card but are not catalog models.
    let requiresCatalogAvailability: Bool
    var generationPackage: GenerationPackageV1? = nil

    var id: String {
        [
            modelId,
            target.provider.rawValue,
            target.transport.rawValue,
            target.endpoint,
            target.binding?.modelParam ?? "",
        ].joined(separator: "|")
    }

    var providerLabel: String { target.provider.displayName }

    @MainActor
    var isCurrentlyAvailable: Bool {
        get async {
            guard requiresCatalogAvailability else { return true }
            await ModelCatalog.shared.currentIndex(activation: .current())
            return isAvailable(activation: .current())
        }
    }

    @MainActor
    func isAvailable(activation: @autoclosure () -> ProviderActivation, catalog: ModelCatalog = .shared) -> Bool {
        guard requiresCatalogAvailability else { return true }
        guard catalog.byId[modelId] != nil,
              ModelPreferences.shared.isEnabled(modelId),
              let binding = target.binding else { return false }
        return activation().isActive(binding.provider, binding.transport)
            && ProviderManifest.bindings(forModelId: modelId, catalog: catalog).contains(binding)
    }
}

struct SpendPipelineScope: Equatable, Sendable {
    let dataRoot: URL
    let phase: String?
    let tool: ToolName
    let declaredPack: String?
    let declaredBinding: ProjectPackBinding?
    let declaredProductionContract: HostProductionContractBinding?
    let bindingResolution: ProjectPluginSettings.BindingResolution

    init(
        dataRoot: URL,
        phase: String?,
        tool: ToolName,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?,
        bindingResolution: ProjectPluginSettings.BindingResolution
    ) {
        self.dataRoot = dataRoot
        self.phase = phase
        self.tool = tool
        self.declaredPack = declaredPack
        self.declaredBinding = declaredBinding
        self.declaredProductionContract = declaredProductionContract
        self.bindingResolution = bindingResolution
    }
}

struct SpendPipelineMutationLease {
    let coordinator: PipelinePhaseRunCoordinator
    let dataRoot: URL
    let id: UUID
}

extension SpendPipelineScope {
    @MainActor
    func acquireMutation(editor: EditorViewModel, label: String) throws -> SpendPipelineMutationLease {
        let expectedRoot = dataRoot.standardizedFileURL.resolvingSymlinksInPath()
        guard let workingRoot = editor.workingRoot,
              let currentDataRoot = DataRootResolver.dataRoot(of: workingRoot),
              currentDataRoot.standardizedFileURL.resolvingSymlinksInPath() == expectedRoot else {
            throw ToolError("The project changed while approval was open. Review the request and try again.")
        }
        guard editor.declaredPluginName == declaredPack,
              editor.declaredPluginBinding == declaredBinding,
              editor.declaredProductionContract == declaredProductionContract else {
            throw ToolError("The project format changed while approval was open. Review the request and try again.")
        }
        let projectHome = FrameInventory.projectHome(of: expectedRoot)
        guard ProjectPluginSettings.bindingResolution(projectURL: projectHome) == bindingResolution else {
            throw ToolError("The project format binding changed while approval was open. Review the request and try again.")
        }
        do {
            _ = try ProjectPackGate.requireLiveMutation(
                projectURL: projectHome,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
        } catch {
            throw ToolError(
                "The project format binding changed while approval was open: "
                    + error.localizedDescription
            )
        }
        let currentPhase = try editor.pipelineAgentHarness.guardCurrentPhaseWork(
            tool: tool,
            dataRoot: expectedRoot,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
        guard currentPhase == phase else {
            throw ToolError("The pipeline phase changed while approval was open. Review the request and try again.")
        }
        guard let id = editor.pipelinePhaseRunCoordinator.beginMutation(
            projectRoot: expectedRoot,
            label: phase ?? label
        ) else {
            let active = editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: expectedRoot)
                ?? "pipeline work"
            throw ToolError("Can't start the approved operation while \(active) is running. Wait for it to finish.")
        }
        return SpendPipelineMutationLease(
            coordinator: editor.pipelinePhaseRunCoordinator,
            dataRoot: expectedRoot,
            id: id
        )
    }
}

enum SpendSelectionScope: String, Equatable, Sendable, Codable {
    case image
    case video
    case audio
    case upscale
}

enum SpendSelectionPreferences {
    private static let defaultsKeyPrefix = "agentSpendApprovalSelection"

    static func defaultsKey(for scope: SpendSelectionScope) -> String {
        "\(defaultsKeyPrefix).\(scope.rawValue)"
    }

    static func applyingStoredSelection(
        to approval: SpendApproval,
        defaults: UserDefaults = .standard
    ) -> SpendApproval {
        guard let scope = approval.selectionScope,
              let stored = defaults.dictionary(forKey: defaultsKey(for: scope)),
              let providerRaw = stored["provider"] as? String,
              let provider = GenerationProvider(rawValue: providerRaw) else {
            return approval
        }
        let optionID = stored["option_id"] as? String
        let modelID = stored["model_id"] as? String
        if let requirement = approval.modelRequirement, !requirement.isUserChoice {
            guard requirement.unavailableReason == nil,
                  let preferred = approval.options.first(where: {
                      $0.modelId == requirement.modelId && $0.id == optionID
                  }) ?? approval.options.first(where: {
                      $0.modelId == requirement.modelId && $0.target.provider == provider
                  }) else {
                return approval
            }
            return approval.preferring(preferred)
        }
        guard let recommended = approval.options.first(where: {
            $0.id == approval.recommendedOptionId
        }) else { return approval }
        let preferred = approval.options.first { $0.id == optionID && $0.modelId == recommended.modelId }
            ?? approval.options.first {
                $0.target.provider == provider && $0.modelId == modelID && $0.modelId == recommended.modelId
            }
            ?? approval.options.first {
                $0.target.provider == provider && $0.modelId == recommended.modelId
            }
        guard let preferred else { return approval }
        return approval.preferring(preferred)
    }

    /// A one-time change away from a required model never becomes the default for later requests.
    static func record(
        _ option: SpendOption,
        for approval: SpendApproval,
        defaults: UserDefaults = .standard
    ) {
        guard let scope = approval.selectionScope,
              approval.modelRequirement?.isModelChange(option) != true else { return }
        defaults.set([
            "option_id": option.id,
            "model_id": option.modelId,
            "provider": option.target.provider.rawValue,
        ], forKey: defaultsKey(for: scope))
    }
}

/// The pending spend confirmation surfaced in the composer dock (never a modal — LOCKED placement).
struct SpendApproval: Identifiable, Equatable, Sendable, Codable {
    let id: String
    let recommendedOptionId: String
    /// Valid model/provider combinations for this exact operation. The recommended option is first.
    let options: [SpendOption]
    /// Verb for the action, e.g. "Generate video", used on the approve button.
    let actionLabel: String
    let providerScope: [GenerationProvider]
    let selectionScope: SpendSelectionScope?
    let requiresGenerationPackage: Bool?
    let preparationRevision: String?
    let modelRequirement: SpendModelRequirement?
    /// The use case whose project preferred model the user may set while approving.
    let modelTask: GenerationTask?
    /// The user confirms this one request, also below the cost limit and under a phase approval.
    let requiresConfirmation: Bool
    /// What the image must show, in the agent's one sentence.
    let expected: String?

    init(
        id: String,
        recommendedOptionId: String,
        options: [SpendOption],
        actionLabel: String,
        providerScope: [GenerationProvider]? = nil,
        selectionScope: SpendSelectionScope? = nil,
        requiresGenerationPackage: Bool = false,
        preparationRevision: String? = nil,
        modelRequirement: SpendModelRequirement? = nil,
        modelTask: GenerationTask? = nil,
        expected: String? = nil,
        requiresConfirmation: Bool = false
    ) {
        self.id = id
        self.recommendedOptionId = recommendedOptionId
        self.options = options
        self.actionLabel = actionLabel
        self.selectionScope = selectionScope
        self.requiresGenerationPackage = requiresGenerationPackage
        self.preparationRevision = preparationRevision ?? (requiresGenerationPackage ? UUID().uuidString : nil)
        self.modelRequirement = modelRequirement
        self.modelTask = modelTask
        self.requiresConfirmation = requiresConfirmation
        self.expected = expected
        var seen = Set<GenerationProvider>()
        self.providerScope = (providerScope ?? options.map(\.target.provider)).filter {
            seen.insert($0).inserted
        }
    }

    func replacingOptions(_ options: [SpendOption]) -> Self {
        Self(id: id, recommendedOptionId: recommendedOptionId, options: options, actionLabel: actionLabel,
            providerScope: providerScope, selectionScope: selectionScope,
            requiresGenerationPackage: requiresGenerationPackage == true, preparationRevision: preparationRevision,
            modelRequirement: modelRequirement, modelTask: modelTask, expected: expected,
            requiresConfirmation: requiresConfirmation)
    }

    func preferring(_ preferred: SpendOption) -> Self {
        Self(id: id, recommendedOptionId: preferred.id,
            options: [preferred] + options.filter { $0.id != preferred.id }, actionLabel: actionLabel,
            providerScope: providerScope, selectionScope: selectionScope,
            requiresGenerationPackage: requiresGenerationPackage == true, preparationRevision: preparationRevision,
            modelRequirement: modelRequirement, modelTask: modelTask, expected: expected,
            requiresConfirmation: requiresConfirmation)
    }
}
