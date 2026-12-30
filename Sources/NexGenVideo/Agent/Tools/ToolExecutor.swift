import CoreFoundation
import Foundation
import NexGenEngine

enum ToolFailureKind: Sendable, Equatable {
    case agentCorrection
    case reviewChangedSource
    case reopenProject
    case hostBusy
    case phaseRecordRepair
    case approvalStructure

    var hostAction: AgentHostStateRecord.Action {
        switch self {
        case .reviewChangedSource: .reviewChangedSource
        case .reopenProject: .reopenProject
        case .hostBusy: .retryAfterHostRecovery
        case .agentCorrection, .phaseRecordRepair, .approvalStructure: .agentCorrection
        }
    }
}

struct ToolError: LocalizedError, Sendable {
    let message: String
    let kind: ToolFailureKind

    init(_ message: String, kind: ToolFailureKind = .agentCorrection) {
        self.message = message
        self.kind = kind
    }

    var errorDescription: String? { message }
}

extension Error {
    /// The error's own sentence; a plain Swift error keeps its case and values, which name the wrong field.
    var agentMessage: String { (self as? any LocalizedError)?.errorDescription ?? "\(self)" }
}

enum ToolIntegerArgument {
    static let maximumFrame = Int(Int32.max)
    static let frameBounds = 0...maximumFrame

    static func exact(
        _ value: Any,
        in bounds: ClosedRange<Int> = Int.min...Int.max
    ) -> Int? {
        guard type(of: value) != Bool.self else { return nil }
        if type(of: value) == Int.self, let integer = value as? Int {
            return bounds.contains(integer) ? integer : nil
        }
        if type(of: value) == Double.self, let double = value as? Double {
            return exact(double, in: bounds)
        }
        if let number = value as? NSNumber {
            guard CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else {
                return nil
            }
            let numberType = String(cString: number.objCType)
            if numberType != "f", numberType != "d",
               let integer = Int(number.stringValue) {
                return bounds.contains(integer) ? integer : nil
            }
            return exact(number.doubleValue, in: bounds)
        }
        return nil
    }

    static func exact(
        _ value: Double,
        in bounds: ClosedRange<Int> = Int.min...Int.max
    ) -> Int? {
        guard value.isFinite,
              value.rounded(.towardZero) == value,
              let integer = Int(exactly: value),
              bounds.contains(integer) else { return nil }
        return integer
    }

    static func rounded(
        _ value: Double,
        rule: FloatingPointRoundingRule = .toNearestOrAwayFromZero,
        in bounds: ClosedRange<Int> = Int.min...Int.max
    ) -> Int? {
        guard value.isFinite,
              let integer = Int(exactly: value.rounded(rule)),
              bounds.contains(integer) else { return nil }
        return integer
    }
}

/// Shared by the MCP server and the in-app agent.
/// Tool implementations live in the `ToolExecutor+*.swift` extension files.
@MainActor
final class ToolExecutor {
    typealias PhaseMutationRecorder = @MainActor (
        _ editor: EditorViewModel,
        _ phase: String,
        _ dataRoot: URL,
        _ captureLineage: Bool,
        _ declaredPack: String?,
        _ declaredBinding: ProjectPackBinding?,
        _ declaredProductionContract: HostProductionContractBinding?
    ) async throws -> Void

    typealias CatalogReadiness = @MainActor () async -> Bool
    typealias CatalogDiscoveryProgressProvider = @MainActor () -> CatalogDiscoveryProgress
    typealias AudioAnalysisConfiguration = @MainActor (EngineRegistry) -> Void

    private let editorProvider: () -> EditorViewModel?
    let providerActivation: () -> ProviderActivation
    let productionRouteCandidates: ProductionRouteCandidateProvider
    let catalogReadiness: CatalogReadiness
    let catalogDiscoveryProgress: CatalogDiscoveryProgressProvider
    let modelAvailability: ModelAvailabilityGate
    let isModelEnabled: @MainActor (String) -> Bool
    let modelSetupChoices: @MainActor () -> ModelSetupChoices
    let modelCatalog: ModelCatalog
    private let phaseMutationRecorder: PhaseMutationRecorder
    let configureAudioAnalysis: AudioAnalysisConfiguration
    var editor: EditorViewModel? { editorProvider() }

    /// The hard gate refuses a phase's work tool until every earlier gate is approved. ON by default so
    /// EVERY production executor (agent + MCP runtime) enforces it; unit tests that exercise a tool in
    /// isolation opt out (they scaffold minimal state and don't walk the gate chain).
    private let enforceHardGates: Bool

    init(
        editor: EditorViewModel,
        enforceHardGates: Bool = true,
        providerActivation: @escaping () -> ProviderActivation = { ProviderActivation.current() },
        modelCatalog: ModelCatalog = .shared,
        productionRouteCandidates: ProductionRouteCandidateProvider? = nil,
        catalogReadiness: @escaping CatalogReadiness = { await CatalogDiscovery.ensureCurrent() },
        catalogDiscoveryProgress: CatalogDiscoveryProgressProvider? = nil,
        modelAvailability: ModelAvailabilityGate = .shared,
        isModelEnabled: (@MainActor (String) -> Bool)? = nil,
        modelSetupChoices: @escaping @MainActor () -> ModelSetupChoices = { ModelPreferences.shared.choices },
        phaseMutationRecorder: @escaping PhaseMutationRecorder = ToolExecutor.defaultPhaseMutationRecorder,
        configureAudioAnalysis: @escaping AudioAnalysisConfiguration = { AudioAnalysisRuntime.configure($0) },
        generationQuoteLoader: @escaping GenerationBudgetGuard.QuoteLoader = LiveGenerationPricing.quote,
        spendApprovalDefaults: UserDefaults = .standard
    ) {
        let editorProvider: () -> EditorViewModel? = { [weak editor] in editor }
        self.editorProvider = editorProvider
        self.enforceHardGates = enforceHardGates
        self.providerActivation = providerActivation
        self.modelCatalog = modelCatalog
        self.catalogReadiness = catalogReadiness
        self.catalogDiscoveryProgress = catalogDiscoveryProgress ?? { CatalogDiscovery.progress() }
        self.modelAvailability = modelAvailability
        self.isModelEnabled = isModelEnabled ?? { ModelPreferences.shared.isEnabled($0, in: editorProvider()) }
        self.modelSetupChoices = modelSetupChoices
        self.phaseMutationRecorder = phaseMutationRecorder
        self.configureAudioAnalysis = configureAudioAnalysis
        self.generationQuoteLoader = generationQuoteLoader
        self.spendApprovalDefaults = spendApprovalDefaults
        self.productionRouteCandidates = productionRouteCandidates ?? {
            modelCatalog.productionRouteCandidates(activation: $0, in: editorProvider())
        }
    }

    init(
        editorProvider: @escaping () -> EditorViewModel?,
        enforceHardGates: Bool = true,
        providerActivation: @escaping () -> ProviderActivation = { ProviderActivation.current() },
        modelCatalog: ModelCatalog = .shared,
        productionRouteCandidates: ProductionRouteCandidateProvider? = nil,
        catalogReadiness: @escaping CatalogReadiness = { await CatalogDiscovery.ensureCurrent() },
        catalogDiscoveryProgress: CatalogDiscoveryProgressProvider? = nil,
        modelAvailability: ModelAvailabilityGate = .shared,
        isModelEnabled: (@MainActor (String) -> Bool)? = nil,
        modelSetupChoices: @escaping @MainActor () -> ModelSetupChoices = { ModelPreferences.shared.choices },
        phaseMutationRecorder: @escaping PhaseMutationRecorder = ToolExecutor.defaultPhaseMutationRecorder,
        configureAudioAnalysis: @escaping AudioAnalysisConfiguration = { AudioAnalysisRuntime.configure($0) },
        generationQuoteLoader: @escaping GenerationBudgetGuard.QuoteLoader = LiveGenerationPricing.quote,
        spendApprovalDefaults: UserDefaults = .standard
    ) {
        self.editorProvider = editorProvider
        self.enforceHardGates = enforceHardGates
        self.providerActivation = providerActivation
        self.modelCatalog = modelCatalog
        self.catalogReadiness = catalogReadiness
        self.catalogDiscoveryProgress = catalogDiscoveryProgress ?? { CatalogDiscovery.progress() }
        self.modelAvailability = modelAvailability
        self.isModelEnabled = isModelEnabled ?? { ModelPreferences.shared.isEnabled($0, in: editorProvider()) }
        self.modelSetupChoices = modelSetupChoices
        self.phaseMutationRecorder = phaseMutationRecorder
        self.configureAudioAnalysis = configureAudioAnalysis
        self.generationQuoteLoader = generationQuoteLoader
        self.spendApprovalDefaults = spendApprovalDefaults
        self.productionRouteCandidates = productionRouteCandidates ?? {
            modelCatalog.productionRouteCandidates(activation: $0, in: editorProvider())
        }
    }

    static let defaultPhaseMutationRecorder: PhaseMutationRecorder = {
        editor,
        phase,
        dataRoot,
        captureLineage,
        declaredPack,
        declaredBinding,
        declaredProductionContract in
        try await editor.pipelineAgentHarness.recordPhaseMutation(
            phase: phase,
            dataRoot: dataRoot,
            captureLineage: captureLineage,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
    }

    private var agentUndoStack: [String] = []
    var feedbackState = FeedbackState()
    private var pipelineRepairAttempts = PipelineRepairAttempts()
    private(set) var lastPipelineWriteFailed = false

    /// Refused prompts waiting for their one rewrite, by refusal id.
    var openPromptRefusals = OpenPromptRefusals()
    var rejectedStoryboard: RejectedStoryboard?

    func resetPipelineRepairAttempts() { pipelineRepairAttempts.reset() }

    let imageObservations = ImageObservationCache()

    func requirePhaseIdle(
        _ editor: EditorViewModel,
        dataRoot: URL
    ) throws {
        guard let running = editor.pipelinePhaseRunCoordinator.runningPhase(
            projectRoot: dataRoot
        ) else { return }
        throw ToolError(
            "Can't change pipeline state while \(running) is running. Wait for the phase to finish.",
            kind: .hostBusy
        )
    }

    func mutationPackDeclaration(
        _ editor: EditorViewModel,
        dataRoot: URL
    ) throws -> ProjectPackGate.MutationDeclaration {
        try mutationPackDeclaration(
            editor,
            projectURL: FrameInventory.projectHome(of: dataRoot)
        )
    }

    func mutationPackDeclaration(
        _ editor: EditorViewModel,
        projectURL: URL
    ) throws -> ProjectPackGate.MutationDeclaration {
        let target = projectURL.standardizedFileURL.resolvingSymlinksInPath()
        if let workingRoot = editor.workingRoot,
           workingRoot.standardizedFileURL.resolvingSymlinksInPath() == target {
            return ProjectPackGate.MutationDeclaration(
                packName: editor.declaredPluginName,
                binding: editor.declaredPluginBinding,
                productionContract: editor.declaredProductionContract
            )
        }
        do {
            return try ProjectPackGate.captureMutationDeclaration(
                projectURL: projectURL
            )
        } catch {
            throw ToolError(error.localizedDescription, kind: .reopenProject)
        }
    }

    func reserveDurablePipelineMutation(
        tool: ToolName,
        phase: String?,
        dataRoot: URL,
        editor: EditorViewModel
    ) throws -> UUID? {
        guard tool != .runPhase, tool != .getRenderReviewInputs, tool.isDurableWrite else { return nil }
        return try reservePipelineMutation(
            label: phase ?? tool.rawValue,
            dataRoot: dataRoot,
            editor: editor
        )
    }

    func reservePipelineMutation(
        label: String,
        dataRoot: URL,
        editor: EditorViewModel
    ) throws -> UUID {
        guard let id = editor.pipelinePhaseRunCoordinator.beginMutation(
            projectRoot: dataRoot,
            label: label
        ) else {
            let active = editor.pipelinePhaseRunCoordinator.runningPhase(
                projectRoot: dataRoot
            ) ?? "pipeline phase"
            throw ToolError(
                "Can't change pipeline state while \(active) is running. "
                    + "Wait for the phase to finish.",
                kind: .hostBusy
            )
        }
        return id
    }

    func currentPhaseIfEnforced(
        tool: ToolName,
        editor: EditorViewModel,
        dataRoot: URL
    ) throws -> String? {
        guard enforceHardGates else { return nil }
        let declaration = try mutationPackDeclaration(
            editor,
            dataRoot: dataRoot
        )
        return try editor.pipelineAgentHarness.guardCurrentPhaseWork(
            tool: tool,
            dataRoot: dataRoot,
            declaredBinding: declaration.binding,
            declaredProductionContract: declaration.productionContract,
            confirmed: GenerationBatchPreparation.current?.bible
        )
    }

    func confirmBible(_ editor: EditorViewModel) async throws -> ApprovedBibleCheck? {
        guard enforceHardGates, let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return nil }
        return try await editor.pipelineAgentHarness.prepareApprovedBible(tool: .generateImage, dataRoot: root,
            declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
    }

    func spendPipelineScope(
        tool: ToolName,
        editor: EditorViewModel
    ) throws -> SpendPipelineScope? {
        guard let dataRoot = editor.workingRoot.flatMap({
            DataRootResolver.dataRoot(of: $0)
        }) else { return nil }
        let phase = try currentPhaseIfEnforced(
            tool: tool,
            editor: editor,
            dataRoot: dataRoot
        )
        let declaration = try mutationPackDeclaration(
            editor,
            dataRoot: dataRoot
        )
        return SpendPipelineScope(
            dataRoot: dataRoot,
            phase: phase,
            tool: tool,
            declaredPack: declaration.packName,
            declaredBinding: declaration.binding,
            declaredProductionContract: declaration.productionContract,
            bindingResolution: ProjectPluginSettings.bindingResolution(
                projectURL: FrameInventory.projectHome(of: dataRoot)
            )
        )
    }

    func execute(
        name: String,
        args: [String: Any],
        origin: ToolCallOrigin = .direct,
        toolUseID: String? = nil
    ) async -> ToolResult {
        guard let tool = ToolName(rawValue: name) else {
            return .error("Unknown tool: \(name)")
        }
        guard let editor else { return .error("Editor not available") }
        let origin = normalizedToolCallOrigin(origin, editor: editor)
        let hostTurnReference = editor.agentService.captureHostTurnReference(
            origin: origin
        )
        let hostRun = editor.agentService.hostToolStarted(for: origin.chatSessionID)
        defer { editor.agentService.hostToolEnded(hostRun) }
        let before = editor.timeline
        var result: ToolResult
        var guardedPhase: String?
        var guardedRoot: URL?
        var guardedDeclaration: ProjectPackGate.MutationDeclaration?
        var hostStatePhase: String?
        var hostStateRoot: URL?
        var mutationLease: (root: URL, id: UUID)?
        var ledgerTransaction: PipelineLedgerWriter.ToolTransaction?
        var artifactBefore: HostArtifactSnapshot?
        let writesArtifact = tool.isCanonicalArtifactWriter
        var writerEntered = false
        var writerReturnedSuccess = false
        var phaseRecordFailed = false
        var failureKind: ToolFailureKind = .agentCorrection
        let hostStateID = UUID()
        let hostToolUseID = toolUseID
        defer {
            if let mutationLease {
                editor.pipelinePhaseRunCoordinator.endMutation(
                    projectRoot: mutationLease.root,
                    id: mutationLease.id
                )
            }
            ledgerTransaction?.finish()
        }
        let started = ContinuousClock.now
        Log.agent.notice(
            "tool start name=\(tool.rawValue)",
            telemetry: "Agent tool started",
            data: ["tool": tool.rawValue, "projectId": editor.projectId ?? "unknown"]
        )
        var bible = Result<ApprovedBibleCheck?, any Error>.success(nil)
        if enforceHardGates, tool.usesCurrentPipelinePhase,
           let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) {
            do {
                bible = .success(try await editor.pipelineAgentHarness.prepareApprovedBible(tool: tool, dataRoot: root,
                    declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract))
            } catch { bible = .failure(error) }
        }
        do {
            if let reason = ColorReferenceComparisonStore.refusal(tool: tool, editor: editor, origin: origin, turn: hostTurnReference) {
                throw ToolError(reason)
            }
            if let reason = editor.agentService.captionRevisionRefusal(tool: tool, origin: origin) {
                throw ToolError(reason)
            }
            if let reason = editor.agentService.mediaOrganizationRefusal(tool: tool, origin: origin) {
                throw ToolError(reason)
            }
            if let reason = editor.agentService.toolCallBlockReason(
                tool: tool,
                args: args,
                origin: origin
            ) {
                throw ToolError(reason)
            }
            guard let schema = ToolDefinitions.all.first(where: { $0.name == tool })?.inputSchema else {
                throw ToolError("Tool schema unavailable: \(tool.rawValue)")
            }
            try validateToolInput(in: args, against: schema, path: tool.rawValue)
            let resolved = try expandingIdPrefixes(in: args, editor: editor)
            if tool == .getRenderReviewInputs {
                let root = try resolveDataRoot(resolved, editor: editor)
                try await PipelineRenderReviewWriter.waitForNativeCapture(editor: editor, root: root, owner: origin.chatSessionID)
            }
            if writesArtifact {
                hostStatePhase = tool.advancingPhase(args: resolved)
                hostStateRoot = try? resolveDataRoot(resolved, editor: editor)
            }
            if enforceHardGates {
                if let phase = tool.advancingPhase(args: resolved) {
                    let root = try resolveDataRoot(resolved, editor: editor)
                    let declaration = try mutationPackDeclaration(
                        editor,
                        dataRoot: root
                    )
                    guardedPhase = phase
                    guardedRoot = root
                    guardedDeclaration = declaration
                    try editor.pipelineAgentHarness.guardPhaseWork(
                        tool: tool,
                        phase: phase,
                        dataRoot: root,
                        declaredBinding: declaration.binding,
                        declaredProductionContract: declaration.productionContract
                    )
                } else if tool.usesCurrentPipelinePhase {
                    let root = try resolveDataRoot(resolved, editor: editor)
                    let declaration = try mutationPackDeclaration(
                        editor,
                        dataRoot: root
                    )
                    guardedPhase = try editor.pipelineAgentHarness.guardCurrentPhaseWork(
                        tool: tool,
                        dataRoot: root,
                        declaredBinding: declaration.binding,
                        declaredProductionContract: declaration.productionContract,
                        confirmed: try bible.get()
                    )
                    guardedRoot = root
                    guardedDeclaration = declaration
                }
            }
            if tool != .runPhase, let guardedRoot {
                try requirePhaseIdle(editor, dataRoot: guardedRoot)
            }
            if tool != .runPhase,
               tool.isDurableWrite,
               let guardedRoot {
                let id = try reserveDurablePipelineMutation(
                    tool: tool,
                    phase: guardedPhase,
                    dataRoot: guardedRoot,
                    editor: editor
                )
                mutationLease = id.map { (root: guardedRoot, id: $0) }
            }
            if tool.isDurableWrite,
               let mutationRoot = guardedRoot ?? (try? resolveDataRoot(resolved, editor: editor)) {
                let declaration: ProjectPackGate.MutationDeclaration
                if let guardedDeclaration {
                    declaration = guardedDeclaration
                } else {
                    declaration = try mutationPackDeclaration(
                        editor,
                        dataRoot: mutationRoot
                    )
                }
                do {
                    _ = try ProjectPackGate.requireLiveMutation(
                        projectURL: FrameInventory.projectHome(of: mutationRoot),
                        declaredPack: declaration.packName,
                        declaredBinding: declaration.binding,
                        declaredProductionContract: declaration.productionContract
                    )
                } catch {
                    throw ToolError(error.localizedDescription, kind: .reopenProject)
                }
            }
            if tool.isDurableWrite,
               tool != .writeShotlist,
               editor.projectURL != nil {
                guard let key = editor.openWorkingCopyKey else {
                    throw ToolError(
                        "The project working copy is unavailable. Reopen the project before writing.",
                        kind: .reopenProject
                    )
                }
                do {
                    try ProjectWorkingCopy.markDirty(key: key)
                } catch {
                    throw ToolError(error.localizedDescription, kind: .reopenProject)
                }
            }
            if writesArtifact,
               artifactBefore == nil,
               let hostStateRoot {
                artifactBefore = await hostArtifactSnapshot(
                    phase: hostStatePhase,
                    dataRoot: hostStateRoot
                )
            }
            if writesArtifact, let phase = hostStatePhase {
                editor.agentService.recordHostState(
                    AgentHostStateRecord(
                        id: hostStateID,
                        toolUseID: hostToolUseID,
                        state: .draft,
                        phase: phase,
                        toolName: tool.rawValue,
                        action: .none,
                        artifactPath: artifactBefore?.path,
                        byteComparison: nil,
                        previousSHA256: artifactBefore?.bytes.map {
                            FileDigest.sha256(of: $0)
                        },
                        currentSHA256: nil
                    ),
                    origin: origin,
                    toolUseID: hostToolUseID,
                    turnReference: hostTurnReference
                )
            }
            if [.setLedgerAttribute, .lockLedgerAttribute, .removeLedgerAttribute].contains(tool) {
                let root = try resolveDataRoot(resolved, editor: editor)
                let declaration = try mutationPackDeclaration(editor, dataRoot: root)
                if mutationLease == nil {
                    mutationLease = (root, try reservePipelineMutation(label: "Revise Attribute", dataRoot: root, editor: editor))
                }
                guard let mutationLease, mutationLease.root == root else { throw ToolError("The Ledger mutation lease changed.") }
                ledgerTransaction = try PipelineLedgerWriter.ToolTransaction(editor: editor, dataRoot: root,
                    declaration: declaration, lease: mutationLease.id)
            }
            writerEntered = writesArtifact
            result = try await run(
                tool,
                editor,
                resolved,
                guardedPhase: guardedPhase,
                origin: origin,
                toolUseID: hostToolUseID,
                hostStateID: hostStateID,
                hostTurnReference: hostTurnReference,
                ledgerTransaction: ledgerTransaction
            )
            // Shot Planning's writer can write and then ask what is on an object.
            writerReturnedSuccess = writesArtifact
                && !result.isError
                && (result.turnDisposition == .continueTurn || tool == .writeShotPlanningDraft)
            if let transaction = ledgerTransaction {
                if let lease = mutationLease {
                    editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: lease.root, id: lease.id)
                    mutationLease = nil
                }
                transaction.finish()
                ledgerTransaction = nil
            }
            if tool != .runPhase,
               ![ToolName.setLedgerAttribute, .lockLedgerAttribute, .removeLedgerAttribute].contains(tool),
               !ProductionWorkflowV2.newWriterNames.contains(tool.rawValue),
               ![ToolName.writeBrief, .writeTreatment, .writeShotlist].contains(tool),
               !result.isError,
               result.turnDisposition == .continueTurn,
               let phase = guardedPhase,
               let root = guardedRoot,
               tool.invalidatesPhaseState {
                if mutationLease == nil {
                    try requirePhaseIdle(editor, dataRoot: root)
                }
                let declaration: ProjectPackGate.MutationDeclaration
                if let guardedDeclaration {
                    declaration = guardedDeclaration
                } else {
                    declaration = try mutationPackDeclaration(
                        editor,
                        dataRoot: root
                    )
                }
                do {
                    let captureLineage = tool.writesPhaseArtifact
                    // Render lineage needs the assembled film; the assembly writer captures it.
                    try await phaseMutationRecorder(editor, phase, root, captureLineage && phase != "render",
                        declaration.packName, declaration.binding, declaration.productionContract)
                    await editor.refreshEngineState()
                } catch {
                    phaseRecordFailed = true
                    failureKind = .phaseRecordRepair
                    result = .error(
                        "The artifact bytes were written, but the host could not record the "
                            + "phase mutation. The written bytes remain in the working copy. "
                            + "Repair the phase record before approval: \(error.localizedDescription)"
                    )
                }
            }
            if ProductionWorkflowV2.newWriterNames.contains(tool.rawValue), !result.isError,
               result.turnDisposition == .continueTurn || writerReturnedSuccess {
                // These writers record their own phase change; the visible project state still has to follow it.
                await editor.refreshEngineState()
            }
            // Record any edit that actually changed the timeline so `undo` can revert it.
            if tool != .undo, !result.isError, editor.timeline != before,
               let actionName = editor.undoManager?.undoActionName {
                agentUndoStack.append(actionName)
            }
        } catch let err as ToolError {
            failureKind = err.kind
            result = .error(err.message)
        } catch {
            result = .error(error.localizedDescription)
        }
        let state = await hostStateRecord(
            tool: tool,
            writesArtifact: writesArtifact,
            args: args,
            result: result,
            phase: hostStatePhase ?? guardedPhase,
            dataRoot: hostStateRoot ?? guardedRoot,
            artifactBefore: artifactBefore,
            writerEntered: writerEntered,
            writerReturnedSuccess: writerReturnedSuccess,
            phaseRecordFailed: phaseRecordFailed,
            failureKind: failureKind,
            pendingApproval: editor.agentService.pendingGateApproval,
            toolUseID: hostToolUseID,
            hostStateID: hostStateID
        )
        if let state {
            editor.agentService.recordHostState(
                state,
                origin: origin,
                toolUseID: hostToolUseID,
                turnReference: hostTurnReference
            )
            if state.state == .persistedPhaseRecordFailed,
               !phaseRecordFailed {
                let detail = result.content.compactMap { block -> String? in
                    guard case .text(let text) = block else { return nil }
                    return text
                }.joined(separator: " ")
                result = .error(
                    "The writer reported an error after the project artifact bytes changed. "
                        + "The changed bytes remain in the working copy, but phase bookkeeping "
                        + "must be repaired before approval. Writer error: \(detail)"
                )
            }
        }
        // A successful pipeline write diverges the working copy from the saved package — mark the
        // document edited so ⌘S persists it and the user is warned before closing without saving.
        if (!result.isError || writerReturnedSuccess
            || state?.state == .persistedPhaseRecordFailed),
           result.turnDisposition == .continueTurn || writerReturnedSuccess,
           tool.isDurableWrite {
            editor.onPipelineChanged?()
        }
        if writesArtifact {
            lastPipelineWriteFailed = result.isError
            let failure = PipelineRepairAttempts.noProgress(
                isError: result.isError,
                errorText: result.content.compactMap { block -> String? in
                    if case .text(let value) = block { return value }
                    return nil
                }.joined(separator: " "),
                byteComparison: state?.byteComparison
            )
            if failure == nil { editor.agentService.clearPipelineRepair(origin: origin) }
            let scope = PipelineRepairAttempts.scope(
                projectRoot: (hostStateRoot ?? guardedRoot ?? editor.workingRoot)?.path,
                phase: hostStatePhase ?? guardedPhase,
                tool: tool.rawValue
            )
            // Host-busy refusals wait on the host, not on an agent correction.
            let waitsOnHost = result.isError && failureKind == .hostBusy
            if !waitsOnHost,
               pipelineRepairAttempts.record(scope: scope, failure: failure), let failure {
                editor.agentService.pausePipelineRepair(tool: tool.rawValue, detail: failure, origin: origin)
                result = ToolResult(content: [.text("Repeated attempts without progress. The host paused this repair attempt and preserved the existing artifacts. Do not ask the user for internal identifiers or keep retrying. Read get_project_state.execution_input_contract and list_models.production_routes when explicitly resumed. " + failure)],
                    isError: true, turnDisposition: .suspendTurn)
            }
        }
        feedbackState.record(result, for: tool)
        let elapsed = started.duration(to: .now).seconds
        editor.agentService.recordToolTime(elapsed, failed: result.isError, origin: origin)
        let telemetry = result.isError ? "Agent tool failed" : "Agent tool finished"
        let payload: Telemetry.Payload = [
            "tool": tool.rawValue,
            "durationSeconds": elapsed,
            "timelineChanged": editor.timeline != before
        ]
        if result.isError {
            Log.agent.warning(
                "tool failed name=\(tool.rawValue) duration=\(elapsed)",
                telemetry: telemetry,
                data: payload
            )
        } else {
            Log.agent.notice(
                "tool ok name=\(tool.rawValue) duration=\(elapsed)",
                telemetry: telemetry,
                data: payload
            )
        }
        // Shorten on the post-run state so newly created ids in summaries are shortened too.
        return shorteningIds(in: result, editor: editor)
    }

    struct HostArtifactSnapshot: Sendable {
        let path: String
        let exists: Bool
        let bytes: Data?
    }

    private func hostStateRecord(
        tool: ToolName,
        writesArtifact: Bool,
        args: [String: Any],
        result: ToolResult,
        phase guardedPhase: String?,
        dataRoot: URL?,
        artifactBefore: HostArtifactSnapshot?,
        writerEntered: Bool,
        writerReturnedSuccess: Bool,
        phaseRecordFailed: Bool,
        failureKind: ToolFailureKind,
        pendingApproval: GateApproval?,
        toolUseID: String?,
        hostStateID: UUID
    ) async -> AgentHostStateRecord? {
        let phase = guardedPhase ?? tool.advancingPhase(args: args)
        if writesArtifact, let phase {
            guard writerEntered else {
                let action = failureKind.hostAction
                guard action != .agentCorrection else { return nil }
                return AgentHostStateRecord(
                    id: hostStateID,
                    toolUseID: toolUseID,
                    state: .writeBlocked,
                    phase: phase,
                    toolName: tool.rawValue,
                    action: action,
                    artifactPath: nil,
                    byteComparison: nil,
                    previousSHA256: nil,
                    currentSHA256: nil
                )
            }
            let artifactAfter: HostArtifactSnapshot?
            if let dataRoot {
                artifactAfter = await hostArtifactSnapshot(
                    phase: phase,
                    dataRoot: dataRoot
                )
            } else {
                artifactAfter = nil
            }
            let comparison = compare(before: artifactBefore, after: artifactAfter)
            let state: AgentHostStateRecord.State
            let action: AgentHostStateRecord.Action
            if writerReturnedSuccess, !phaseRecordFailed {
                state = .persisted
                action = .reviewForApproval
            } else if phaseRecordFailed
                || comparison == .created
                || comparison == .changed {
                state = .persistedPhaseRecordFailed
                action = .agentCorrection
            } else if comparison == .unchanged {
                state = .writeRejected
                action = failureKind.hostAction
            } else {
                state = .writeOutcomeUnavailable
                action = failureKind.hostAction
            }
            return AgentHostStateRecord(
                id: hostStateID,
                toolUseID: toolUseID,
                state: state,
                phase: phase,
                toolName: tool.rawValue,
                action: action,
                artifactPath: artifactAfter?.path ?? artifactBefore?.path,
                byteComparison: comparison,
                previousSHA256: artifactBefore?.bytes.map {
                    FileDigest.sha256(of: $0)
                },
                currentSHA256: artifactAfter?.bytes.map {
                    FileDigest.sha256(of: $0)
                }
            )
        }

        let requestsApproval = tool == .approveGate || (
            tool == .setGateState
                && (args["state"] as? String).flatMap(GateState.init(rawValue:))
                    .map(GateApproval.isApproval) == true
        )
        guard requestsApproval,
              !result.isError,
              result.turnDisposition == .suspendTurn,
              let phase = (args["phase"] as? String)?.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ),
              !phase.isEmpty,
              let payload = result.content.compactMap({ block -> String? in
                  guard case .text(let text) = block else { return nil }
                  return text
              }).first.flatMap({ text -> [String: Any]? in
                  guard let data = text.data(using: .utf8) else { return nil }
                  guard let object = try? JSONSerialization.jsonObject(with: data) else {
                      return nil
                  }
                  return object as? [String: Any]
              }),
              payload["status"] as? String == "approval_pending",
              payload["phase"] as? String == phase,
              payload["requested_phase"] as? String == phase,
              payload["new_request"] as? Bool == true,
              pendingApproval?.phase == phase else { return nil }
        return AgentHostStateRecord(
            id: hostStateID,
            toolUseID: toolUseID,
            state: .checked,
            phase: phase,
            toolName: tool.rawValue,
            action: .reviewForApproval,
            artifactPath: pendingApproval?.artifactFingerprint?.path,
            byteComparison: nil,
            previousSHA256: nil,
            currentSHA256: pendingApproval?.artifactFingerprint?.sha256
        )
    }

    func hostArtifactSnapshot(
        phase: String?,
        dataRoot: URL
    ) async -> HostArtifactSnapshot? {
        guard let phase,
              let url = currentArtifactURL(phase: phase, dataRoot: dataRoot) else {
            return nil
        }
        return await Task.detached(priority: .utility) {
            let root = dataRoot.standardizedFileURL
            let candidate = url.standardizedFileURL
            let lexicalPrefix = root.path + "/"
            guard candidate.path.hasPrefix(lexicalPrefix) else { return nil }
            let relativePath = String(candidate.path.dropFirst(lexicalPrefix.count))
            let resolvedRoot = root.resolvingSymlinksInPath()
            let target = candidate.resolvingSymlinksInPath()
            let resolvedPrefix = resolvedRoot.path + "/"
            guard target.path.hasPrefix(resolvedPrefix) else { return nil }
            let manager = FileManager.default
            guard manager.fileExists(atPath: target.path) else {
                return HostArtifactSnapshot(
                    path: relativePath,
                    exists: false,
                    bytes: nil
                )
            }
            let values = try? target.resourceValues(forKeys: [
                .isRegularFileKey,
                .fileSizeKey,
            ])
            let maximumBytes = 16 * 1_024 * 1_024
            guard values?.isRegularFile == true,
                  let fileSize = values?.fileSize,
                  fileSize >= 0,
                  fileSize <= maximumBytes else {
                return HostArtifactSnapshot(
                    path: relativePath,
                    exists: true,
                    bytes: nil
                )
            }
            guard let handle = try? FileHandle(forReadingFrom: target) else {
                return HostArtifactSnapshot(
                    path: relativePath,
                    exists: true,
                    bytes: nil
                )
            }
            defer { try? handle.close() }
            guard let bytes = try? handle.read(upToCount: maximumBytes + 1),
                  bytes.count <= maximumBytes else {
                return HostArtifactSnapshot(
                    path: relativePath,
                    exists: true,
                    bytes: nil
                )
            }
            return HostArtifactSnapshot(
                path: relativePath,
                exists: true,
                bytes: bytes
            )
        }.value
    }

    func currentArtifactURL(phase: String, dataRoot: URL) -> URL? {
        guard let editor, let declaration = try? mutationPackDeclaration(editor, dataRoot: dataRoot),
              (try? resolvedWorkflow(dataRoot: dataRoot, declaration: declaration)) != nil else { return nil }
        let path: String
        switch phase {
        case "project_init": path = PipelineLayout.projectFile
        case "analysis": return AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot)
        case "brief": path = PipelineLayout.briefFile
        case "production_design": path = PipelineLayout.productionDesignFile
        case "treatment": path = PipelineLayout.treatmentCurrentFile
        case "script": path = ScriptV1.currentPath
        case "storyboard": path = StoryboardV2.currentPath
        case "shot_planning": path = ShotPlanningDraftV1.currentPath
        case "bible": path = PipelineLayout.bibleFile
        case "shotlist":
            guard let revision = try? (ProductionPlanningLineageV2.latestProjectionRevision(dataRoot: dataRoot) ?? 1) else { return nil }
            path = ProductionPlanProjectionV1.versionPath(revision)
        case "sanity": path = PipelineLayout.sanityReportFile
        case "frames": path = PipelineLayout.framesManifestFile
        case "render_review": path = RenderReviewV1.currentPath
        case "render": path = PipelineLayout.renderManifestFile(phase: "final")
        default: return nil
        }
        return PipelineLayout.url(path, in: dataRoot)
    }

    private func compare(
        before: HostArtifactSnapshot?,
        after: HostArtifactSnapshot?
    ) -> AgentHostStateRecord.ByteComparison {
        guard let before, let after else { return .unavailable }
        if !before.exists, !after.exists { return .unchanged }
        if before.exists, !after.exists { return .changed }
        guard after.exists, let current = after.bytes else { return .unavailable }
        if !before.exists { return .created }
        guard let previous = before.bytes else { return .unavailable }
        return previous == current ? .unchanged : .changed
    }

    private func normalizedToolCallOrigin(
        _ origin: ToolCallOrigin,
        editor: EditorViewModel
    ) -> ToolCallOrigin {
        guard case .embeddedRuntime(
            let chatSessionID,
            let runtimeGenerationID
        ) = origin,
              !editor.agentService.sessions.contains(where: { $0.id == chatSessionID }) else {
            return origin
        }
        return .externalMCP(sessionID: runtimeGenerationID)
    }

    private func run(
        _ tool: ToolName,
        _ editor: EditorViewModel,
        _ args: [String: Any],
        guardedPhase: String?,
        origin: ToolCallOrigin,
        toolUseID: String?,
        hostStateID: UUID,
        hostTurnReference: AgentHostTurnReference?,
        ledgerTransaction: PipelineLedgerWriter.ToolTransaction? = nil
    ) async throws -> ToolResult {
        try Self.requireShownViews(tool, args)
        switch tool {
        case .getProductionKnowledge: return try getProductionKnowledge(args)
        case .getTimeline:   return try await getTimeline(editor, args)
        case .manageMarkers: return try manageMarkers(editor, args)
        case .getMedia:      return try getMedia(editor)
        case .inspectMedia:  return try await inspectMedia(editor, args)
        case .getTranscript: return try await getTranscript(editor, args, origin: origin)
        case .inspectTimeline: return try await inspectTimeline(editor, args)
        case .searchMedia:   return try await searchMedia(editor, args)
        case .applyColor:    return try await applyColor(editor, args)
        case .applyEffect:   return try applyEffect(editor, args)
        case .inspectColor:  return try await inspectColor(editor, args)
        case .proposeColorMatch:
            return try await ColorReferenceComparisonStore.receive(args: args, editor: editor, origin: origin)
        case .addClips:         return try addClips(editor, args)
        case .insertClips:      return try insertClips(editor, args)
        case .removeClips:      return try removeClips(editor, args)
        case .removeTracks:     return try removeTracks(editor, args)
        case .reorderTrack:     return try reorderTrack(editor, args)
        case .moveClips:        return try moveClips(editor, args)
        case .setClipProperties: return try setClipProperties(editor, args)
        case .setKeyframes:     return try setKeyframes(editor, args)
        case .splitClip:        return try splitClip(editor, args)
        case .rippleTrim:       return try rippleTrim(editor, args)
        case .slipClip:         return try slipClip(editor, args)
        case .rippleDeleteRanges: return try rippleDeleteRanges(editor, args)
        case .removeWords:   return try await removeWords(editor, args)
        case .syncAudio:     return try await syncAudio(editor, args)
        case .undo:          return try undo(editor)
        case .addTexts:      return try addTexts(editor, args)
        case .addCaptions:   return try await addCaptions(editor, args)
        case .exportProject: return try await exportProject(editor, args)
        case .showDialog: return try await showDialog(editor, args, origin: origin)
        case .showBlocks: return try showBlocks(args)
        case .showResultSummary: return try showResultSummary(args)
        case .recordPromptTechnique: return try await recordPromptTechnique(editor, args, turn: hostTurnReference)
        case .recordImageVerdict: return try await recordImageVerdictTool(editor, args)
        case .recordStoryVariants: return try await recordStoryVariantsTool(editor, args)
        case .compilePrompt: return try await compilePrompt(editor, args, origin: origin)
        case .compileStoryboardSketch: return try await compileStoryboardSketchTool(editor, args, origin: origin)
        case .assignStoryboardSketch: return try assignStoryboardSketchTool(editor, args)
        case .generateVideo:
            try requireRenderResolution(editor)
            try await awaitOfferedModels([(.generateVideo, args.string("model"))])
            return try await finishingOneTimeModelChoices(editor) {
                try await self.generate(editor, args, type: .video, origin: origin)
            }
        case .generateImage:
            try await awaitOfferedModels([(.generateImage, args.string("model"))])
            return try await finishingOneTimeModelChoices(editor) {
                try await self.generate(editor, args, type: .image, origin: origin)
            }
        case .prepareGenerationBatch:
            try requireRenderResolution(editor)
            return try await finishingOneTimeModelChoices(editor) {
                try await self.prepareGenerationBatch(editor, args, origin: origin)
            }
        case .getGenerationBatches:
            return try await getGenerationBatches(editor, args)
        case .generateAudio:
            try await awaitOfferedModels([(.generateAudio, args.string("model"))])
            return try await finishingOneTimeModelChoices(editor) {
                try await self.generateAudio(editor, args, origin: origin)
            }
        case .upscaleMedia:
            try await awaitOfferedModels([(.upscaleMedia, args.string("model"))])
            return try await finishingOneTimeModelChoices(editor) {
                try await self.upscaleMedia(editor, args, origin: origin)
            }
        case .importMedia:   return try await importMedia(editor, args)
        case .listModels:
            try await awaitModelIndex()
            return try listModels(args, preferences: editor.projectModelPreferences)
        case .proposeModel:
            try await awaitModelIndex()
            return try proposeModel(editor, args, origin: origin)
        case .proposeMediaOrganization: return try proposeMediaOrganization(editor, args, origin: origin)
        case .proposeCaptionRevision: return try await proposeCaptionRevision(editor, args, origin: origin)
        case .listFolders:   return listFolders(editor)
        case .createFolder:  return try createFolder(editor, args)
        case .moveToFolder:  return try moveToFolder(editor, args)
        case .renameMedia:   return try renameMedia(editor, args)
        case .renameFolder:  return try renameFolder(editor, args)
        case .deleteMedia:   return try deleteMedia(editor, args)
        case .deleteFolder:  return try deleteFolder(editor, args)
        case .sendFeedback:  return try await sendFeedback(editor, args)
        case .getProjectState:      return try getProjectState(editor, args, origin: origin)
        case .listPhases:           return try listPhasesTool(editor, args)
        case .getBible:             return try getBible(editor, args)
        case .runSanity:            return try runSanityTool(editor, args)
        case .suggestPatterns:      return try suggestPatternsTool(editor, args)
        case .recordAffect:         return try recordAffectTool(editor, args)
        case .writeAnalysisInterpretation:
            return try writeAnalysisInterpretationTool(editor, args)
        case .writeBrief:           return try await writeProductionBriefTool(editor, args)
        case .writeProductionDesign: return try writeProductionDesignTool(editor, args)
        case .writeTreatment:       return try writeTreatmentTool(editor, args)
        case .writeScript: return try writeScriptTool(editor, args)
        case .writeStoryboardBundle: return try await writeStoryboardBundleTool(editor, args)
        case .writeShotPlanningDraft: return try await writeShotPlanningDraftTool(editor, args, origin: origin)
        case .prepareProductionAssets: return try await prepareProductionAssetsTool(editor, args)
        case .getRenderReviewInputs:
            return try await renderReviewInputsTool(editor, args, origin: origin, toolUseID: toolUseID)
        case .writeBible:           return try await writeBibleTool(editor, args)
        case .writeShotlist:        return try await writeProductionPlanTool(editor, args)
        case .getPattern:           return try getPatternTool(editor, args)
        case .approveGate:
            return try await approveGateTool(
                editor,
                args,
                origin: origin,
                toolUseID: toolUseID,
                hostStateID: hostStateID,
                hostTurnReference: hostTurnReference
            )
        case .rewind: return try rewindTool(editor, args, origin: origin, toolUseID: toolUseID, hostStateID: hostStateID, hostTurnReference: hostTurnReference)
        case .estimateCost:         return try estimateCostTool(editor, args)
        case .showArtifact:         return try showArtifactTool(editor, args)
        case .listProjectFiles:     return try listProjectFilesTool(editor, args)
        case .copyProjectFile:
            return try copyProjectFileTool(
                editor,
                args,
                currentPhase: guardedPhase
            )
        case .runPhase:             return try await runPhaseTool(editor, args)
        case .attachSong:           return try await attachSongTool(editor, args)
        case .nextRenderShot:       return try await nextRenderShotTool(editor, args)
        case .recordRender:         return try await recordRenderTool(editor, args)
        case .getRenderManifest:    return try await getRenderManifestTool(editor, args)
        case .getFramesManifest:    return try getFramesManifestTool(editor, args)
        case .saveFrameAudit:       return try await saveFrameAuditTool(editor, args)
        case .getFrameAudit:        return try getFrameAuditTool(editor, args)
        case .cropToAspect:         return try await cropToAspectTool(editor, args)
        case .extractScene3dPovs:   return try extractScene3dPovsTool(editor, args)
        case .assembleTimeline:     return try await assembleTimelineTool(editor, args)
        case .getLedger:            return try getLedgerTool(editor, args)
        case .setLedgerAttribute:   return try await setLedgerAttributeTool(editor, args, transaction: ledgerTransaction)
        case .lockLedgerAttribute:  return try await lockLedgerAttributeTool(editor, args, transaction: ledgerTransaction)
        case .removeLedgerAttribute: return try await removeLedgerAttributeTool(editor, args, transaction: ledgerTransaction)
        case .resolveModel:         return try resolveModelTool(editor, args)
        case .getUIContract:        return try getUIContractTool(editor)
        case .setGateState:
            return try await setGateStateTool(
                editor,
                args,
                origin: origin,
                toolUseID: toolUseID,
                hostStateID: hostStateID,
                hostTurnReference: hostTurnReference
            )
        case .runProviderTool:      return try await runProviderTool(editor, args, origin: origin)
        }
    }

    /// Storyboard, Shot Planning, Shot List and the prompts check their own texts. This covers what is written before
    /// them and what the agent says about a picture.
    static func requireShownViews(_ tool: ToolName, _ args: [String: Any]) throws {
        switch tool {
        case .writeBrief: try FinishedPromptGate.requireShownViews(in: args, label: "Brief")
        case .recordStoryVariants: try FinishedPromptGate.requireShownViews(in: args, label: "Story variant")
        case .writeTreatment:
            // A treatment the user supplied stays word for word.
            let origin = args.string("origin").flatMap(TreatmentOrigin.init(rawValue:))
            guard origin != .userSupplied, origin != .userRevision else { return }
            try FinishedPromptGate.requireShownViews(in: args, label: "Treatment")
        case .writeScript: try FinishedPromptGate.requireShownViews(in: args, label: "Script")
        case .writeProductionDesign: try FinishedPromptGate.requireShownViews(in: args, label: "Production Design")
        case .writeBible: try FinishedPromptGate.requireShownViews(in: args, label: "Bible")
        case .setLedgerAttribute: try FinishedPromptGate.requireShownViews(in: args, label: "Attribute")
        case .renameMedia, .proposeMediaOrganization: try FinishedPromptGate.requireShownViews(in: args, label: "Media")
        // What a request says about its picture; the prompt itself is judged by FinishedPromptGate.review.
        case .generateImage, .generateVideo, .prepareGenerationBatch:
            try FinishedPromptGate.requireShownViews(in: args, label: "Request")
        default: return
        }
    }

    /// Reverts the assistant's most recent timeline edit. Refuses to undo the user's own edits.
    func undo(_ editor: EditorViewModel) throws -> ToolResult {
        guard let expected = agentUndoStack.last else {
            throw ToolError("No assistant edit to undo this session. The user's own edits are theirs to undo.")
        }
        guard let undoManager = editor.undoManager, undoManager.canUndo else {
            agentUndoStack.removeAll()
            throw ToolError("Nothing to undo.")
        }
        guard undoManager.undoActionName == expected else {
            throw ToolError("The most recent change ('\(undoManager.undoActionName)') wasn't made by the assistant — not undoing it.")
        }
        let before = editor.timeline
        undoManager.undo()
        guard editor.timeline != before else {
            agentUndoStack.removeAll()
            throw ToolError("Couldn't undo '\(expected)'. The timeline is unchanged.")
        }
        agentUndoStack.removeLast()
        return .ok("Undid: \(expected). The timeline is restored to its state before that edit; re-read with get_timeline or get_transcript before editing again.")
    }

    // Shared helpers used by tool extensions in other files.

    func asset(_ id: String, editor: EditorViewModel, label: String = "Media asset") throws -> MediaAsset {
        guard let asset = editor.mediaAssets.first(where: { $0.id == id }) else {
            throw ToolError("\(label) not found: \(id)")
        }
        return asset
    }

    func resolveFolderId(
        _ args: [String: Any], editor: EditorViewModel, fallbackReferences: [MediaAsset] = []
    ) throws -> String? {
        if let id = args.string("folderId") {
            guard editor.folder(id: id) != nil else {
                throw ToolError("folderId not found: \(id)")
            }
            return id
        }
        return fallbackReferences.last?.folderId
    }

    nonisolated static func jsonString(_ obj: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func withUndoGroup<T>(_ editor: EditorViewModel, actionName: String, _ work: () throws -> T) rethrows -> T {
        editor.undoManager?.beginUndoGrouping()
        defer {
            editor.undoManager?.setActionName(actionName)
            editor.undoManager?.endUndoGrouping()
        }
        return try work()
    }

    let generationQuoteLoader: GenerationBudgetGuard.QuoteLoader
    let spendApprovalDefaults: UserDefaults
    var promptCompilationCheckpoint: (@MainActor @Sendable () async throws -> Void)?
}

func validateToolInput(
    in value: Any,
    against schema: [String: Any],
    path: String
) throws {
    if let alternatives = schema["anyOf"] as? [[String: Any]] {
        var firstError: ToolError?
        var matchingTypeError: ToolError?
        var preferredError: ToolError?
        let preferredAlternative = preferredAnyOfAlternative(
            for: value,
            in: alternatives
        )
        var matches = false
        for (index, alternative) in alternatives.enumerated() {
            do {
                try validateToolInput(in: value, against: alternative, path: path)
                matches = true
                break
            } catch let error as ToolError {
                firstError = firstError ?? error
                if schemaTypeMatches(value, type: alternative["type"] as? String) {
                    matchingTypeError = matchingTypeError ?? error
                }
                if preferredAlternative == index {
                    // The chosen shape's own rule tells the agent how to correct the call.
                    preferredError = (alternative["description"] as? String)
                        .map { ToolError("\(error.message). \($0)", kind: error.kind) } ?? error
                }
            }
        }
        if !matches {
            throw preferredError ?? matchingTypeError ?? firstError
                ?? ToolError("\(path): does not match any allowed schema")
        }
    }

    let type = schema["type"] as? String
    switch type {
    case "object":
        guard let object = value as? [String: Any] else {
            throw ToolError("\(path): expected object")
        }
        let properties = objectSchemaProperties(schema["properties"])
        let additional = schema["additionalProperties"]
        let required = Set(schema["required"] as? [String] ?? [])
        if let minimum = schema["minProperties"] as? Int, object.count < minimum {
            throw ToolError("\(path): expected at least \(minimum) field(s)")
        }
        if let maximum = schema["maxProperties"] as? Int, object.count > maximum {
            throw ToolError("\(path): expected at most \(maximum) field(s)")
        }
        let missing = required.subtracting(object.keys)
        if let key = missing.sorted().first {
            throw ToolError("\(path): missing required field '\(key)'")
        }

        for key in object.keys.sorted() {
            let childPath = path.isEmpty ? key : "\(path).\(key)"
            let childValue = object[key]!
            if let childSchema = properties[key] {
                try validateToolInput(in: childValue, against: childSchema, path: childPath)
            } else if let allowsAdditional = additional as? Bool {
                if !allowsAdditional {
                    throw ToolError("\(path): unknown field '\(key)'")
                }
            } else if let additionalSchema = additional as? [String: Any] {
                try validateToolInput(
                    in: childValue,
                    against: additionalSchema,
                    path: childPath
                )
            } else {
                throw ToolError("\(path): object schema has no additionalProperties policy")
            }
        }
    case "array":
        guard let values = value as? [Any] else {
            throw ToolError("\(path): expected array")
        }
        if let minimum = schema["minItems"] as? Int, values.count < minimum {
            throw ToolError("\(path): expected at least \(minimum) item(s)")
        }
        if let maximum = schema["maxItems"] as? Int, values.count > maximum {
            throw ToolError("\(path): expected at most \(maximum) item(s)")
        }
        guard let itemSchema = schema["items"] as? [String: Any] else {
            throw ToolError("\(path): array schema has no items policy")
        }
        for (index, item) in values.enumerated() {
            try validateToolInput(
                in: item,
                against: itemSchema,
                path: "\(path)[\(index)]"
            )
        }
    case "string":
        guard let string = value as? String else {
            throw ToolError("\(path): expected string")
        }
        if let minimum = schema["minLength"] as? Int,
           string.count < minimum {
            throw ToolError("\(path): expected at least \(minimum) character(s)")
        }
        if let maximum = schema["maxLength"] as? Int,
           string.count > maximum {
            throw ToolError("\(path): expected at most \(maximum) character(s)")
        }
        if let pattern = schema["pattern"] as? String,
           string.range(of: pattern, options: .regularExpression) == nil {
            throw ToolError("\(path): expected pattern \(pattern). \(schema["description"] as? String ?? "Correct this field using the tool schema.")")
        }
    case "integer":
        guard isJSONNumber(value, integerOnly: true) else {
            throw ToolError("\(path): expected integer")
        }
        guard ToolIntegerArgument.exact(value) != nil else {
            throw ToolError("\(path): integer is outside the supported range")
        }
        try validateNumericBounds(value, schema: schema, path: path)
    case "number":
        guard isJSONNumber(value, integerOnly: false) else {
            if !isJSONBoolean(value), let number = value as? NSNumber,
               !number.doubleValue.isFinite {
                throw ToolError("\(path): expected finite number")
            }
            throw ToolError("\(path): expected number")
        }
        try validateNumericBounds(value, schema: schema, path: path)
    case "boolean":
        guard isJSONBoolean(value) else { throw ToolError("\(path): expected boolean") }
    case nil:
        break
    default:
        throw ToolError("\(path): unsupported schema type '\(type ?? "?")'")
    }

    if let allowed = schema["enum"] as? [String] {
        guard let string = value as? String, allowed.contains(string) else {
            throw ToolError(
                "\(path): expected one of \(allowed.joined(separator: ", ")) (got \(String(describing: value)))"
            )
        }
    }
}

private func preferredAnyOfAlternative(
    for value: Any,
    in alternatives: [[String: Any]]
) -> Int? {
    guard let object = value as? [String: Any] else { return nil }
    for key in object.keys.sorted() {
        guard let string = object[key] as? String else { continue }
        let matches = alternatives.indices.filter { index in
            let properties = objectSchemaProperties(
                alternatives[index]["properties"]
            )
            return (properties[key]?["enum"] as? [String])?.contains(string) == true
        }
        if matches.count == 1 { return matches[0] }
    }
    return nil
}

private func schemaTypeMatches(_ value: Any, type: String?) -> Bool {
    switch type {
    case "object": return value is [String: Any]
    case "array": return value is [Any]
    case "string": return value is String
    case "integer", "number": return !isJSONBoolean(value) && value is NSNumber
    case "boolean": return isJSONBoolean(value)
    case nil: return true
    default: return false
    }
}

private func isJSONNumber(_ value: Any, integerOnly: Bool) -> Bool {
    guard !isJSONBoolean(value), let number = value as? NSNumber else { return false }
    let double = number.doubleValue
    guard double.isFinite else { return false }
    if !integerOnly { return true }
    return double.isFinite && double.rounded(.towardZero) == double
}

private func isJSONBoolean(_ value: Any) -> Bool {
    if type(of: value) == Bool.self { return true }
    guard let number = value as? NSNumber else { return false }
    return CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID()
}

private func validateNumericBounds(
    _ value: Any,
    schema: [String: Any],
    path: String
) throws {
    guard let number = value as? NSNumber else { return }
    let double = number.doubleValue
    if let minimum = schema["minimum"] as? NSNumber,
       double < minimum.doubleValue {
        throw ToolError("\(path): expected at least \(minimum)")
    }
    if let maximum = schema["maximum"] as? NSNumber,
       double > maximum.doubleValue {
        throw ToolError("\(path): expected at most \(maximum)")
    }
    if let minimum = schema["exclusiveMinimum"] as? NSNumber,
       double <= minimum.doubleValue {
        throw ToolError("\(path): expected more than \(minimum)")
    }
    if let maximum = schema["exclusiveMaximum"] as? NSNumber,
       double >= maximum.doubleValue {
        throw ToolError("\(path): expected less than \(maximum)")
    }
}

private func objectSchemaProperties(_ value: Any?) -> [String: [String: Any]] {
    if let properties = value as? [String: [String: Any]] {
        return properties
    }
    guard let properties = value as? [String: Any] else { return [:] }
    return properties.compactMapValues { $0 as? [String: Any] }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

/// Throws if `entry` carries any keys outside `allowed`. `path` prefixes the error (e.g. "entries[3]").
func validateUnknownKeys(_ entry: [String: Any], allowed: Set<String>, path: String) throws {
    let unknown = Set(entry.keys).subtracting(allowed)
    guard unknown.isEmpty else {
        throw ToolError("\(path): unknown field(s) '\(unknown.sorted().joined(separator: "', '"))'. Allowed: \(allowed.sorted().joined(separator: ", ")).")
    }
}

protocol DecodableToolArgs: Decodable {
    static var allowedKeys: Set<String> { get }
}

func decodeToolArgs<T: DecodableToolArgs>(_ dict: [String: Any], path: String) throws -> T {
    try validateUnknownKeys(dict, allowed: T.allowedKeys, path: path)
    if let badPath = firstNonFiniteNumberPath(in: dict, path: path) {
        throw ToolError("\(badPath): value must be finite")
    }
    let data: Data
    do { data = try JSONSerialization.data(withJSONObject: dict) }
    catch { throw ToolError("\(path): could not re-serialize args (\(error.localizedDescription))") }
    do {
        return try JSONDecoder().decode(T.self, from: data)
    } catch let e as DecodingError {
        throw ToolError(formatDecodingError(e, path: path))
    } catch {
        throw ToolError("\(path): \(error.localizedDescription)")
    }
}

private func firstNonFiniteNumberPath(in value: Any, path: String) -> String? {
    if let d = value as? Double, !d.isFinite { return path }
    if let n = value as? NSNumber, !n.doubleValue.isFinite { return path }
    if let arr = value as? [Any] {
        for (i, v) in arr.enumerated() {
            if let p = firstNonFiniteNumberPath(in: v, path: "\(path)[\(i)]") { return p }
        }
    }
    if let dict = value as? [String: Any] {
        for (k, v) in dict {
            if let p = firstNonFiniteNumberPath(in: v, path: "\(path).\(k)") { return p }
        }
    }
    return nil
}

private func formatDecodingError(_ error: DecodingError, path: String) -> String {
    func prefix(_ ctx: DecodingError.Context) -> String {
        let trail = ctx.codingPath.map { k in
            k.intValue.map { "[\($0)]" } ?? ".\(k.stringValue)"
        }.joined()
        return path + trail
    }
    switch error {
    case .keyNotFound(let key, let ctx):
        return "\(prefix(ctx)): missing required field '\(key.stringValue)'"
    case .typeMismatch(let type, let ctx):
        return "\(prefix(ctx)): expected \(type), got something else"
    case .valueNotFound(let type, let ctx):
        return "\(prefix(ctx)): missing required \(type) value"
    case .dataCorrupted(let ctx):
        return "\(prefix(ctx)): \(ctx.debugDescription)"
    @unknown default:
        return "\(path): \(error.localizedDescription)"
    }
}

func parseColorHex(_ hex: String?, path: String) throws -> TextStyle.RGBA? {
    guard let hex else { return nil }
    guard let c = TextStyle.RGBA(hex: hex) else {
        throw ToolError("\(path): invalid color '\(hex)'. Expected '#RRGGBB' or '#RRGGBBAA'.")
    }
    return c
}

func parseAlignment(_ raw: String?, path: String) throws -> TextStyle.Alignment? {
    guard let raw else { return nil }
    guard let a = TextStyle.Alignment(rawValue: raw) else {
        throw ToolError("\(path): invalid alignment '\(raw)'. Expected 'left', 'center', or 'right'.")
    }
    return a
}

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? {
        if let v = self[key] as? String, !v.isEmpty { return v }
        return nil
    }
    func int(_ key: String) -> Int? {
        if let v = self[key], let integer = ToolIntegerArgument.exact(v) {
            return integer
        }
        if let v = self[key] as? String { return Int(v) }
        return nil
    }
    func double(_ key: String) -> Double? {
        let value: Double?
        if let v = self[key] as? Double { value = v }
        else if let v = self[key] as? Int { value = Double(v) }
        else if let v = self[key] as? NSNumber { value = v.doubleValue }
        else if let v = self[key] as? String { value = Double(v) }
        else { value = nil }
        if let value, value.isFinite { return value }
        return nil
    }
    func bool(_ key: String) -> Bool? {
        if let v = self[key], isJSONBoolean(v), let boolean = v as? Bool {
            return boolean
        }
        if let v = self[key] as? String { return Bool(v) }
        return nil
    }
    func stringArray(_ key: String) -> [String] {
        (self[key] as? [Any])?.compactMap { $0 as? String } ?? []
    }
    func requireString(_ key: String) throws -> String {
        guard let v = self[key] as? String else { throw ToolError("Missing required argument: \(key)") }
        return v
    }
    func requireInt(_ key: String) throws -> Int {
        guard let v = int(key) else { throw ToolError("Missing required argument: \(key)") }
        return v
    }
}
