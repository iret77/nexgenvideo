import Foundation
import NexGenEngine

enum IntakePlanner {
    static func pending(
        _ steps: [HardStep],
        dataRoot: URL,
        ledger: IntakeLedger,
        workflowID: String? = nil
    ) -> [HardStep] {
        steps.filter { step in
            if step.kind == .script, step.phase == "brief", let workflowID,
               workflowID == HostWorkflowKey.musicvideoV2Contract || workflowID == "core.production.v2" {
                return (try? PipelineStorySourceWriter.confirmedSelection(dataRoot: dataRoot, workflowID: workflowID)) == nil
            }
            return !ledger.isDeclined(step.id)
                && !IntakeSatisfaction.isSatisfied(step.kind, dataRoot: dataRoot)
        }
    }

    static func restoredRepeat(
        _ saved: ChatSessionDecision?, steps: [HardStep], phase: String?,
        binding: ProjectPackBinding?, dataRoot: URL, ledger: IntakeLedger, workflowID: String? = nil
    ) -> HardStep? {
        guard let saved, saved.origin == .direct, saved.dialog.purpose == .workflowIntake,
              let key = saved.intakeKey, key.isRepeat,
              key.packBinding == binding, key.phase == phase,
              let index = steps.firstIndex(where: { $0.id == key.stepID }),
              steps[index].repeatable, !ledger.isDeclined(key.stepID),
              next(Array(steps.prefix(index)), dataRoot: dataRoot, ledger: ledger, workflowID: workflowID) == nil else { return nil }
        let step = steps[index]
        let count = IntakeSatisfaction.fingerprint(step.kind, dataRoot: dataRoot)
        guard count > 0, count == key.fingerprint, key.itemNumber == count + 1,
              saved.dialog.hasSameControls(as: AgentDialog(
                hardStep: step, isRepeat: true, itemNumber: count + 1
              )) else { return nil }
        return step
    }

    static func next(
        _ steps: [HardStep],
        dataRoot: URL,
        ledger: IntakeLedger,
        workflowID: String? = nil
    ) -> HardStep? {
        pending(steps, dataRoot: dataRoot, ledger: ledger, workflowID: workflowID).first
    }
}

@MainActor
enum PipelinePhaseAccess {
    struct Prepared: Sendable {
        let packName: String?
        let contract: ResolvedPhaseContract?
        let order: [String]
        let manifest: HardStepManifest?
    }

    static func prepare(
        dataRoot: URL,
        declaredPack: String? = nil,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?
    ) throws -> Prepared {
        if let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract), workflow.isProductionV2 {
            return try prepare(workflow: workflow)
        }
        let projectURL = FrameInventory.projectHome(of: dataRoot)
        let packName: String?
        do {
            packName = try ProjectPackGate.requireLiveMutation(
                projectURL: projectURL,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
        } catch {
            throw GateBlocked(error.localizedDescription)
        }
        guard let packName else {
            return Prepared(
                packName: nil,
                contract: nil,
                order: coreGatePhases,
                manifest: nil
            )
        }
        return try prepare(packName: packName)
    }

    static func prepare(workflow: HostWorkflowKey) throws -> Prepared {
        let contract = try PhaseContractRuntime.contract(workflow: workflow)
        return Prepared(packName: workflow.packID, contract: contract, order: contract.order, manifest: contract.hardSteps)
    }

    static func prepare(packName: String?) throws -> Prepared {
        guard let packName else {
            return Prepared(
                packName: nil,
                contract: nil,
                order: coreGatePhases,
                manifest: nil
            )
        }
        guard PackCatalog.pack(named: packName) != nil else {
            throw GateBlocked(
                "The \(packName) workflow contract is unavailable. Reopen the project before continuing."
            )
        }
        let contract: ResolvedPhaseContract
        do {
            guard let resolved = try PhaseContractRuntime.contract(activePack: packName) else {
                throw PhaseContractError.unavailable(packName)
            }
            contract = resolved
        } catch {
            throw GateBlocked(error.localizedDescription)
        }
        return Prepared(
            packName: packName,
            contract: contract,
            order: contract.order,
            manifest: contract.hardSteps
        )
    }

    static func requireCurrentPhaseAndIntake(
        _ phase: String,
        dataRoot: URL,
        declaredPack: String? = nil,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?
    ) throws {
        try requireCurrentPhaseAndIntake(
            phase,
            dataRoot: dataRoot,
            prepared: prepare(
                dataRoot: dataRoot,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
        )
    }

    nonisolated static func requireCurrentPhaseAndIntake(
        _ phase: String,
        dataRoot: URL,
        prepared: Prepared
    ) throws {
        guard prepared.contract != nil || prepared.packName != nil else { return }
        let packName = prepared.packName ?? "Core production"
        guard prepared.order.contains(phase) else {
            throw GateBlocked(
                "The \(packName) workflow has no registered phase named \"\(phase)\"."
            )
        }
        guard let manifest = prepared.manifest else {
            throw GateBlocked(
                "The \(packName) workflow contract is unavailable. Reopen the project before continuing."
            )
        }
        try requireCurrentPhase(phase, dataRoot: dataRoot, order: prepared.order)
        guard let step = IntakePlanner.next(
            manifest.steps(for: phase),
            dataRoot: dataRoot,
            ledger: IntakeLedger.load(dataRoot: dataRoot),
            workflowID: prepared.contract?.manifest.contractID
        ) else { return }
        throw GateBlocked(
            "Complete the host-owned \(step.title) card before working on \(PhaseDisplay.label(phase))."
        )
    }

    /// Approval admits only the current unapproved phase, also in legacy generic projects without a contract.
    nonisolated static func requireCurrentApprovalPhase(
        _ phase: String,
        dataRoot: URL,
        prepared: Prepared
    ) throws {
        guard prepared.contract == nil, prepared.packName == nil else {
            try requireCurrentPhaseAndIntake(phase, dataRoot: dataRoot, prepared: prepared)
            return
        }
        guard prepared.order.contains(phase) else {
            throw GateBlocked("The pipeline has no registered phase named \"\(phase)\".")
        }
        try requireCurrentPhase(phase, dataRoot: dataRoot, order: prepared.order)
    }

    nonisolated private static func requireCurrentPhase(
        _ phase: String,
        dataRoot: URL,
        order: [String]
    ) throws {
        let snapshot: ProjectStateBuilder.ProjectState
        do {
            snapshot = try ProjectStateBuilder.buildSnapshot(
                dataRoot: dataRoot,
                order: order
            )
        } catch {
            throw GateBlocked(
                "The pipeline state is unreadable. Repair or restore the project before continuing: \(error)"
            )
        }
        guard snapshot.nextPhase == phase else {
            if let current = snapshot.nextPhase {
                throw GateBlocked(
                    "Can't work on \"\(phase)\" while \"\(current)\" is the current phase. "
                        + "Complete it first, or explicitly rewind the pipeline."
                )
            }
            throw GateBlocked(
                "Can't work on \"\(phase)\": every pipeline phase is already approved. "
                    + "Explicitly rewind the pipeline before changing an approved artifact."
            )
        }
    }
}

@MainActor
final class PipelineAgentHarness {
    struct RuntimeContext: Equatable, Sendable {
        let packID: String?
        let currentPhase: String?
        let instructions: String?
    }

    struct Reconciliation {
        let isReady: Bool
        let agentPrompt: String?
        let failure: String?

        static let blocked = Reconciliation(isReady: false, agentPrompt: nil, failure: nil)
    }

    private struct Context {
        let dataRoot: URL
        let packName: String
        let pack: any Pack
        let contract: ResolvedPhaseContract
        let manifest: HardStepManifest
        let snapshot: ProjectStateBuilder.ProjectState

        var phase: String? { snapshot.nextPhase }

        func agentPrompt() throws -> String? {
            try assembledPrompt(includeStarter: true)
        }

        func runtimeInstructions() throws -> String? {
            try assembledPrompt(includeStarter: false)
        }

        private func assembledPrompt(includeStarter: Bool) throws -> String? {
            let progress = PackProgress(
                nextPhase: snapshot.nextPhase,
                approvedPhases: snapshot.phases.filter(\.approved).count,
                totalPhases: snapshot.phases.count
            )
            var prompt = includeStarter ? pack.starters(for: progress).first?.prompt : nil
            guard let phase = snapshot.nextPhase else { return prompt }
            let phaseDocument = try contract.instructions(for: phase,
                revision: ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot))
            let instructions = phaseDocument.trimmingCharacters(in: .whitespacesAndNewlines)
            if let existing = prompt {
                if !instructions.isEmpty, !existing.contains(instructions) {
                    prompt = "\(existing)\n\nFollow these packaged instructions for the current phase:\n\n\(instructions)"
                }
            } else if !instructions.isEmpty {
                prompt = includeStarter ? instructions : phaseDocument
            }
            guard var prompt else { return nil }
            if let causality = StoryCausalityContext.prompt(dataRoot: dataRoot, phase: phase) {
                prompt += "\n\n" + causality
            }
            if let lyrics = try PipelineRecognizedLyricsContext.prompt(dataRoot: dataRoot, phase: phase, packName: packName) {
                prompt += "\n\n" + lyrics
            }
            if let iteration = try TakeRepairPlan.runtimeInstructions(phase: phase, dataRoot: dataRoot) {
                prompt += "\n\n" + iteration
            }
            if let sequenceRepair = PipelineSequenceReviewStore.repairInstructions(
                dataRoot: dataRoot,
                phase: phase
            ) {
                prompt += "\n\n" + sequenceRepair
            }
            if let style = try ProductionStyleContext.prompt(dataRoot: dataRoot, phase: phase) {
                prompt += "\n\n" + style
            }
            return try PipelineProductionKnowledgeContext.append(to: prompt,
                dataRoot: dataRoot, phase: phase, packName: packName)
        }
    }

    private struct OfferedIntake {
        let step: HardStep
        let isRepeat: Bool
        let itemNumber: Int?
        let dialogID: String
    }

    private struct IntakeResolution {
        let dialogID: String
        let didProvideMaterial: Bool
    }

    enum TreatmentCreationPath: Equatable {
        case agentProposal
        case userSupplied
        case custom
    }

    enum StoryboardCreationPath: Equatable {
        case agentCreated
        case userSupplied
        case custom
    }

    private var offered: OfferedIntake?
    private var intakeResolution: IntakeResolution?
    private var treatmentCreationPath: TreatmentCreationPath?
    private var storyboardCreationPath: StoryboardCreationPath?
    private var storyboardInputReceived = false

    func reset() {
        offered = nil
        intakeResolution = nil
        treatmentCreationPath = nil
        storyboardCreationPath = nil
        storyboardInputReceived = false
    }

    func workflowIntakePhase(dialogID: String) -> String? {
        guard offered?.dialogID == dialogID else { return nil }
        return offered?.step.phase
    }

    func resolveWorkflowIntake(
        dialogID: String,
        didProvideMaterial: Bool,
        editor: EditorViewModel
    ) -> Reconciliation {
        do {
            let resumesGreenfield = try validateWorkflowIntake(
                dialogID: dialogID,
                editor: editor,
                materialAlreadyApplied: didProvideMaterial
            )
            if editor.usesProductionPlanningV2, !didProvideMaterial, !resumesGreenfield,
               offered?.step.phase == "brief", offered?.step.kind == .script {
                try PipelineStorySourceWriter.confirmGreenfield(editor: editor)
            }
        } catch {
            return Reconciliation(
                isReady: false,
                agentPrompt: nil,
                failure: error.localizedDescription
            )
        }
        intakeResolution = IntakeResolution(
            dialogID: dialogID,
            didProvideMaterial: didProvideMaterial
        )
        return reconcile(editor: editor)
    }

    @discardableResult
    func validateWorkflowIntake(
        dialogID: String,
        editor: EditorViewModel,
        materialAlreadyApplied: Bool = false
    ) throws -> Bool {
        guard let offered, offered.dialogID == dialogID else {
            throw ToolError(
                "The workflow intake changed before the answer could be applied. Try again."
            )
        }
        guard let dataRoot = editor.workingRoot.flatMap({
            DataRootResolver.dataRoot(of: $0)
        }) else {
            throw ToolError("The project is unavailable. Reopen it and try again.")
        }
        if let running = editor.pipelinePhaseRunCoordinator.runningPhase(
            projectRoot: dataRoot
        ) {
            throw ToolError(
                "Wait for \(PhaseDisplay.label(running)) to finish before changing workflow inputs."
            )
        }
        guard let packName = try resolvedPack(
            dataRoot: dataRoot,
            declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract
        ) else {
            throw ToolError("The workflow contract is unavailable. Reopen the project and try again.")
        }
        let context = try loadContext(dataRoot: dataRoot, packName: packName, expectedBinding: editor.declaredPluginBinding)
        guard let phase = context.phase, phase == offered.step.phase else {
            let current = context.phase.map { PhaseDisplay.label($0) }
                ?? "the completed workflow"
            throw ToolError(
                "This \(offered.step.title) card belongs to an earlier phase. Continue with \(current)."
            )
        }
        guard context.manifest.steps(for: phase).contains(where: {
            $0.id == offered.step.id
        }) else {
            throw ToolError(
                "The workflow contract changed before the answer could be applied. Reopen the project."
            )
        }
        let registry = PackCatalog.registry(activePack: packName)
        let order = context.contract.order
        let gates = try loadGates(dataRoot: dataRoot)
        do {
            try GateGuard.requirePriorApproved(gates, order: order, phase: phase)
            if let index = order.firstIndex(of: phase), index > 0 {
                let prior = order[index - 1]
                try GateGuard.checkApprovable(
                    phase: prior,
                    dataRoot: dataRoot,
                    requirement: try intakeGateRequirement(phase: prior, dataRoot: dataRoot,
                        binding: editor.declaredPluginBinding, registry: registry)
                )
            }
        } catch let blocked as GateBlocked {
            throw ToolError(blocked.message)
        }
        var resumesGreenfield = false
        if editor.usesProductionPlanningV2, offered.step.phase == "brief", offered.step.kind == .script,
           intakeResolution?.dialogID == dialogID, intakeResolution?.didProvideMaterial == false {
            resumesGreenfield = try PipelineStorySourceWriter.confirmedSelection(dataRoot: dataRoot,
                workflowID: context.contract.manifest.contractID)?.disposition == .greenfield
        }
        if !offered.isRepeat, !materialAlreadyApplied, !resumesGreenfield {
            let current = IntakePlanner.next(
                context.manifest.steps(for: phase),
                dataRoot: dataRoot,
                ledger: IntakeLedger.load(dataRoot: dataRoot),
                workflowID: context.contract.manifest.contractID
            )
            guard current?.id == offered.step.id else {
                throw ToolError(
                    "The workflow intake changed before the answer could be applied. Try again."
                )
            }
        }
        return resumesGreenfield
    }

    func reconcile(editor: EditorViewModel) -> Reconciliation {
        let service = editor.agentService
        if let previous = offered,
           let pending = service.pendingDialog,
           pending.id != previous.dialogID {
            offered = nil
            intakeResolution = nil
        }
        guard service.pendingDialog == nil,
              service.pendingSpendApproval == nil,
              service.pendingGateApproval == nil,
              !service.isStreaming else {
            return .blocked
        }
        guard let dataRoot = editor.workingRoot.flatMap({
            DataRootResolver.dataRoot(of: $0)
        }) else {
            return Reconciliation(isReady: true, agentPrompt: nil, failure: nil)
        }
        let context: Context
        do {
            if let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot,
                expectedPack: editor.declaredPluginBinding, expectedProductionContract: editor.declaredProductionContract),
               workflow.packID == nil {
                let runtime = try runtimeContext(dataRoot: dataRoot, declaredPack: nil, declaredBinding: nil,
                    declaredProductionContract: editor.declaredProductionContract)
                if runtime.currentPhase == "brief",
                   try PipelineStorySourceWriter.confirmedSelection(dataRoot: dataRoot, workflowID: workflow.contractID) == nil {
                    return .blocked
                }
                return Reconciliation(isReady: true, agentPrompt: runtime.instructions, failure: nil)
            }
            guard let packName = try resolvedPack(
                dataRoot: dataRoot,
                declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding,
                declaredProductionContract: editor.declaredProductionContract
            ) else {
                return Reconciliation(
                    isReady: true,
                    agentPrompt: try genericStylePrompt(dataRoot: dataRoot),
                    failure: nil
                )
            }
            context = try loadContext(dataRoot: dataRoot, packName: packName, expectedBinding: editor.declaredPluginBinding)
        } catch {
            return Reconciliation(
                isReady: false,
                agentPrompt: nil,
                failure: error.localizedDescription
            )
        }
        if context.phase != "treatment" {
            treatmentCreationPath = nil
        }
        if context.phase != "storyboard" {
            storyboardCreationPath = nil
            storyboardInputReceived = false
        }

        var ledger = IntakeLedger.load(dataRoot: dataRoot)
        var repeatStep: (step: HardStep, itemNumber: Int)?
        if offered == nil, let phase = context.phase,
           let step = IntakePlanner.restoredRepeat(
            service.sessions.first(where: { $0.id == service.currentSessionId })?.decision,
            steps: context.manifest.steps(for: phase), phase: phase,
            binding: editor.declaredPluginBinding, dataRoot: dataRoot, ledger: ledger,
            workflowID: context.contract.manifest.contractID
           ) {
            if let failure = present(step, isRepeat: true, dataRoot: dataRoot, editor: editor) {
                return Reconciliation(isReady: false, agentPrompt: nil, failure: failure)
            }
            return .blocked
        }
        if let previous = offered {
            guard let resolution = intakeResolution,
                  resolution.dialogID == previous.dialogID else {
                if let failure = present(
                    previous.step,
                    isRepeat: previous.isRepeat,
                    itemNumber: previous.itemNumber,
                    dataRoot: dataRoot,
                    editor: editor
                ) {
                    return Reconciliation(isReady: false, agentPrompt: nil, failure: failure)
                }
                return .blocked
            }
            if resolution.didProvideMaterial {
                if previous.step.repeatable, previous.step.phase == context.phase {
                    repeatStep = (
                        previous.step,
                        (previous.itemNumber ?? 1) + 1
                    )
                }
            } else {
                do {
                    _ = try ProjectPackGate.requireLiveMutation(
                        projectURL: FrameInventory.projectHome(of: dataRoot),
                        declaredPack: editor.declaredPluginName,
                        declaredBinding: editor.declaredPluginBinding,
                        declaredProductionContract: editor.declaredProductionContract
                    )
                    if let key = editor.openWorkingCopyKey {
                        try ProjectWorkingCopy.markDirty(key: key)
                    }
                    ledger = try IntakeLedger.recordDecline(
                        previous.step,
                        dataRoot: dataRoot
                    )
                    editor.onPipelineChanged?()
                } catch {
                    return Reconciliation(
                        isReady: false,
                        agentPrompt: nil,
                        failure: "Couldn't save the \(previous.step.title) decision: "
                            + error.localizedDescription
                    )
                }
            }
            offered = nil
            intakeResolution = nil
        }

        if let repeatStep {
            if let failure = present(
                repeatStep.step,
                isRepeat: true,
                itemNumber: repeatStep.itemNumber,
                dataRoot: dataRoot,
                editor: editor
            ) {
                return Reconciliation(isReady: false, agentPrompt: nil, failure: failure)
            }
            return .blocked
        }
        guard let phase = context.phase,
              let step = IntakePlanner.next(
                  context.manifest.steps(for: phase),
                  dataRoot: dataRoot,
                  ledger: ledger,
                  workflowID: context.contract.manifest.contractID
        ) else {
            let prompt: String?
            do {
                if let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot,
                    expectedPack: editor.declaredPluginBinding, expectedProductionContract: editor.declaredProductionContract),
                   workflow.isProductionV2 {
                    prompt = try runtimeContext(dataRoot: dataRoot, declaredPack: editor.declaredPluginName,
                        declaredBinding: editor.declaredPluginBinding,
                        declaredProductionContract: editor.declaredProductionContract).instructions
                } else {
                    prompt = try context.agentPrompt()
                }
            } catch {
                return Reconciliation(
                    isReady: false,
                    agentPrompt: nil,
                    failure: error.localizedDescription
                )
            }
            return Reconciliation(
                isReady: true,
                agentPrompt: prompt,
                failure: nil
            )
        }
        if let failure = present(
            step,
            isRepeat: false,
            dataRoot: dataRoot,
            editor: editor
        ) {
            return Reconciliation(isReady: false, agentPrompt: nil, failure: failure)
        }
        return .blocked
    }

    func guardPhaseWork(
        tool: ToolName? = nil,
        phase: String,
        dataRoot: URL,
        declaredPack: String? = nil,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?
    ) throws {
        if let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract), workflow.isProductionV2 {
            try guardProductionPhaseWork(tool: tool, phase: phase, dataRoot: dataRoot, workflow: workflow)
            return
        }
        let packName = try resolvedPack(
            dataRoot: dataRoot,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
        let registry = PackCatalog.registry(activePack: packName)
        let contract = try PhaseContractRuntime.contract(activePack: packName)
        let order = contract?.order ?? coreGatePhases
        let gates = try loadGates(dataRoot: dataRoot)
        do {
            try PipelinePhaseAccess.requireCurrentPhaseAndIntake(
                phase,
                dataRoot: dataRoot,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
        } catch let blocked as GateBlocked {
            throw ToolError(blocked.message, kind: .agentCorrection)
        } catch {
            throw ToolError(error.localizedDescription, kind: .agentCorrection)
        }
        if let tool,
           let contract,
           !contract.allowsPhaseBound(tool, phase: phase) {
            throw ToolError(
                "\(tool.rawValue) is not part of the "
                    + "\(PhaseDisplay.label(phase)) phase contract.",
                kind: .agentCorrection
            )
        }
        do {
            try GateGuard.requirePriorApproved(gates, order: order, phase: phase)
        } catch let blocked as GateBlocked {
            throw ToolError(blocked.message, kind: .reviewChangedSource)
        } catch {
            throw ToolError(error.localizedDescription, kind: .reviewChangedSource)
        }
        if let index = order.firstIndex(of: phase), index > 0 {
            let prior = order[index - 1]
            do {
                try GateGuard.checkApprovable(
                    phase: prior,
                    dataRoot: dataRoot,
                    requirement: try PhaseContractRuntime.gateRequirement(
                        activePack: packName,
                        phase: prior,
                        registry: registry
                    )
                )
            } catch let blocked as GateBlocked {
                throw ToolError(blocked.message, kind: .reviewChangedSource)
            } catch {
                throw ToolError(error.localizedDescription, kind: .reviewChangedSource)
            }
        }
    }

    func guardCurrentPhaseWork(
        tool: ToolName,
        dataRoot: URL,
        declaredPack: String? = nil,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?
    ) throws -> String? {
        if let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract), workflow.isProductionV2 {
            let contract = try PhaseContractRuntime.contract(workflow: workflow)
            let state = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: contract.order)
            guard let phase = state.nextPhase else {
                guard contract.allowsPostPipeline(tool) else { throw ToolError("Explicitly rewind the phase that owns this work first.") }
                return nil
            }
            try ProductionBibleGate.require(tool: tool, phase: phase, order: contract.order, dataRoot: dataRoot,
                superseded: workflow.isSupersededMusicvideo)
            try guardProductionPhaseWork(tool: nil, phase: phase, dataRoot: dataRoot, workflow: workflow)
            if phase == "shotlist", ProductionWorkflowV2.sketchPassTools.contains(tool.rawValue) {
                // Sketches rely on the Bible exactly as it was approved, not only on a valid one.
                let registry = PackCatalog.registry(activePack: workflow.packID)
                try PipelineGateEvidenceValidator.requireCurrent(phase: "bible", dataRoot: dataRoot,
                    requirement: PhaseContractRuntime.gateRequirement(workflow: workflow, phase: "bible", registry: registry), workflow: workflow)
            }
            guard contract.allowsSupporting(tool, phase: phase) else {
                throw ToolError("\(tool.rawValue) is unavailable in the current production phase.")
            }
            return phase
        }
        guard let packName = try resolvedPack(
            dataRoot: dataRoot,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        ) else { return nil }
        let context = try loadContext(dataRoot: dataRoot, packName: packName)
        guard let phase = context.phase else {
            if context.contract.allowsPostPipeline(tool) {
                return nil
            }
            throw ToolError(
                "Every pipeline phase is approved. Explicitly rewind the phase "
                    + "that owns this work before using \(tool.rawValue)."
            )
        }
        try guardPhaseWork(
            phase: phase,
            dataRoot: dataRoot,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
        if !context.contract.allowsSupporting(tool, phase: phase) {
            throw ToolError(
                "\(tool.rawValue) is not part of the \(PhaseDisplay.label(phase)) "
                    + "phase contract. Continue with that phase's registered tools."
            )
        }
        return phase
    }

    private func guardProductionPhaseWork(tool: ToolName?, phase: String, dataRoot: URL,
                                           workflow: HostWorkflowKey) throws {
        let prepared = try PipelinePhaseAccess.prepare(workflow: workflow)
        try PipelinePhaseAccess.requireCurrentPhaseAndIntake(phase, dataRoot: dataRoot, prepared: prepared)
        guard let contract = prepared.contract else { throw PhaseContractError.unavailable(workflow.contractID) }
        if let tool, !contract.allowsPhaseBound(tool, phase: phase) {
            throw ToolError("\(tool.rawValue) is outside the exact current production contract.")
        }
        let gates = try loadGates(dataRoot: dataRoot)
        try GateGuard.requirePriorApproved(gates, order: contract.order, phase: phase)
        if let index = contract.order.firstIndex(of: phase), index > 0 {
            let prior = contract.order[index - 1]
            let registry = PackCatalog.registry(activePack: workflow.packID)
            try GateGuard.checkApprovable(phase: prior, dataRoot: dataRoot,
                requirement: PhaseContractRuntime.gateRequirement(workflow: workflow, phase: prior, registry: registry))
        }
    }

    func agentPrompt(dataRoot: URL) throws -> String? {
        guard let packName = try resolvedPack(
            dataRoot: dataRoot,
            declaredPack: nil,
            declaredBinding: nil,
            // Without a mutation binding only the project's own pack is read, never written.
            declaredProductionContract: nil,
            requireMutationBinding: false
        ) else { return try genericStylePrompt(dataRoot: dataRoot) }
        return try loadContext(
            dataRoot: dataRoot,
            packName: packName
        ).agentPrompt()
    }

    func runtimeContext(
        dataRoot: URL,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding?,
        declaredProductionContract: HostProductionContractBinding?,
        timeline: Timeline? = nil,
        resolver: MediaResolver? = nil,
        preparedProduction: PipelineProductionRuntimeContext.Prepared? = nil
    ) throws -> RuntimeContext {
        if let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract), workflow.isProductionV2 {
            let contract = try PhaseContractRuntime.contract(workflow: workflow)
            let snapshot = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: contract.order)
            let instructions: String?
            if let preparedProduction {
                try preparedProduction.requireCurrent(dataRoot: dataRoot, workflow: workflow, phase: snapshot.nextPhase)
                instructions = preparedProduction.instructions
            } else {
                instructions = try snapshot.nextPhase.map {
                    try PipelineProductionRuntimeContext.instructions(dataRoot: dataRoot, workflow: workflow,
                        phase: $0, timeline: timeline, resolver: resolver)
                }
            }
            return RuntimeContext(packID: workflow.packID, currentPhase: snapshot.nextPhase, instructions: instructions)
        }
        guard let packName = try resolvedPack(
            dataRoot: dataRoot,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract,
            requireMutationBinding: true
        ) else {
            return RuntimeContext(
                packID: nil,
                currentPhase: nil,
                instructions: try genericStylePrompt(dataRoot: dataRoot)
            )
        }
        let context = try loadContext(dataRoot: dataRoot, packName: packName)
        return RuntimeContext(
            packID: packName,
            currentPhase: context.phase,
            instructions: try context.runtimeInstructions()
        )
    }

    private func genericStylePrompt(dataRoot: URL) throws -> String? {
        let gates = try YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile)
        let phase = coreGatePhases.first { !gates.get($0).approved } ?? "finish"
        let parts = [try ProductionStyleContext.prompt(dataRoot: dataRoot, phase: phase),
                     StoryCausalityContext.prompt(dataRoot: dataRoot, phase: phase),
                     try TakeRepairPlan.runtimeInstructions(phase: phase, dataRoot: dataRoot)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// `callerHoldsMutation`: the calling tool's own reservation, which ends with its call, is not other running work.
    func guardAgentDecision(
        _ dialog: AgentDialog,
        editor: EditorViewModel,
        callerHoldsMutation: Bool = false
    ) throws {
        guard let dataRoot = editor.workingRoot.flatMap({
            DataRootResolver.dataRoot(of: $0)
        }) else { return }
        let prepared = try PipelinePhaseAccess.prepare(
            dataRoot: dataRoot,
            declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract
        )
        guard let contract = prepared.contract, let manifest = prepared.manifest else { return }
        if let running = editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: dataRoot),
           !callerHoldsMutation || editor.pipelinePhaseRunCoordinator.activeMutation(projectRoot: dataRoot) == nil {
            throw ToolError("Wait for \(PhaseDisplay.label(running)) to finish before presenting a workflow decision.")
        }
        let snapshot = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: prepared.order)
        guard let phase = snapshot.nextPhase else {
            if dialog.workflowDecision != nil {
                throw ToolError(
                    "This workflow decision belongs to an active pipeline phase, but every phase is approved."
                )
            }
            return
        }
        if let step = IntakePlanner.next(
            manifest.steps(for: phase),
            dataRoot: dataRoot,
            ledger: IntakeLedger.load(dataRoot: dataRoot),
            workflowID: contract.manifest.contractID
        ) {
            throw ToolError(
                "Complete the host-owned \(step.title) card before presenting another decision."
            )
        }
        guard prepared.packName == "musicvideo" || contract.manifest.contractID == "core.production.v2" else { return }
        if phase == "brief", dialog.purpose == .chatClarification, dialog.workflowDecision == nil,
           let answered = PhaseDecisionLedger.repeated(dialog, in: try PhaseDecisionLedger.current(phase: phase, dataRoot: dataRoot)) {
            throw ToolError(
                "Already answered in \(PhaseDisplay.label(phase)): “\(answered.question)” = \(answered.answer). Use this answer and do not ask it again; when the user asks to change it, take the new value from their message."
            )
        }
        if phase == "treatment", dialog.workflowDecision == .treatmentPath {
            try PipelineTechniqueDecision.requireRecordedBeforeTreatment(dataRoot: dataRoot)
        }
        switch phase {
        case "project_init":
            throw ToolError(
                "Project Init has no agent-authored decisions. Complete it before presenting a dialog."
            )
        case "analysis":
            let analysisDecisions: Set<AgentDialog.WorkflowDecision> = [
                .analysisTempo,
                .analysisInterpretationReview,
                .analysisTrackReplacement,
            ]
            guard dialog.workflowDecision.map(analysisDecisions.contains) == true else {
                throw ToolError(
                    "Audio Analysis accepts only its bounded tempo, interpretation-review, or track-replacement dialog. Do not ask about story, identity, style, or later phases yet."
                )
            }
            try guardPhaseWork(
                phase: phase,
                dataRoot: dataRoot,
                declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding,
                declaredProductionContract: editor.declaredProductionContract
            )
            if let running = editor.pipelinePhaseRunCoordinator.runningPhase(
                projectRoot: dataRoot
            ) {
                throw ToolError(
                    "Wait for \(PhaseDisplay.label(running)) to finish before presenting the analysis decision."
                )
            }
        case "brief":
            if dialog.purpose == .chatClarification, BriefResolutionBinding.asksForResolution(dialog) {
                throw ToolError(
                    "The Brief's final_resolution is bound to the project resolution set in Project Settings. Do not ask for a resolution or offer resolution options; a change goes through Project Settings."
                )
            }
            if dialog.workflowDecision != nil {
                throw ToolError("The declared workflow decision is not valid during \(PhaseDisplay.label(phase)).")
            }
        case "treatment":
            let hasTreatment = !TreatmentStore.versions(dataRoot: dataRoot).isEmpty
            if hasTreatment {
                if dialog.workflowDecision == .treatmentPath {
                    throw ToolError(
                        "A treatment already exists. Offer continue, revise, or restart instead of asking how to create the first treatment."
                    )
                }
                if dialog.workflowDecision != nil {
                    throw ToolError(
                        "The declared workflow decision is not valid during Treatment."
                    )
                }
                treatmentCreationPath = nil
                return
            }
            let variants = try TreatmentVariants.load(dataRoot: dataRoot)
            let creationPath = try effectiveTreatmentCreationPath(variants: variants, dataRoot: dataRoot)
            if creationPath == nil {
                guard dialog.workflowDecision == .treatmentPath else {
                    throw ToolError(
                        "Before requesting any treatment text, present the Treatment path choice: agent_proposal first (recommended), then user_supplied, with workflowDecision=treatment_path. The user is never required to upload a treatment."
                    )
                }
                try Self.validateTreatmentPathDialog(dialog)
                return
            }
            if dialog.workflowDecision == .treatmentPath {
                throw ToolError(
                    "The Treatment path is already chosen. Continue with that path instead of asking again."
                )
            }
            if dialog.workflowDecision == .treatmentVariant {
                guard let variants else {
                    throw ToolError(
                        "Record the story variants with record_story_variants first. The user picks between cards visible in the Treatment workspace, never between bare labels."
                    )
                }
                try variants.validateSelectionDialog(dialog)
                return
            }
            if dialog.workflowDecision != nil {
                throw ToolError(
                    "The declared workflow decision is not valid during Treatment."
                )
            }
            if creationPath == .agentProposal,
               (dialog.fileIntake != nil || dialog.requestsLongText) {
                throw ToolError(
                    "The user chose an agent-proposed treatment. Create 2–3 variants from the approved analysis, lyrics, Brief, and Production Design; do not request a treatment upload or long-form treatment text."
                )
            }
            if creationPath == .agentProposal, dialog.sections.contains(where: {
                if case .choices = $0.kind { return true }
                return false
            }) {
                throw ToolError(
                    "Choices between story candidates belong in the Treatment workspace. Record them with record_story_variants, then ask with workflowDecision=treatment_variant; do not offer story content as bare labels."
                )
            }
        case "storyboard":
            if contract.manifest.contractID == HostWorkflowKey.musicvideoV2Contract
                || contract.manifest.contractID == "core.production.v2" {
                let path = StoryboardV2.currentPath
                if FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) {
                    _ = try ProjectLocalFile.resolve(path, dataRoot: dataRoot)
                    _ = try YAMLArtifactStore(dataRoot: dataRoot).load(StoryboardV2.self, at: path)
                    throw ToolError("A Storyboard already exists. Show its current native workspace and request its approval once this workflow's Storyboard requirements are met. Revise it only from an explicit user instruction.")
                }
                try Self.guardStoryboardDecision(dialog, hasStoryboard: false,
                    creationPath: try effectiveStoryboardCreationPath(dataRoot: dataRoot), inputReceived: storyboardInputReceived)
                return
            }
            let hasStoryboard = try StoryboardStore.load(
                dataRoot: dataRoot,
                version: .current
            ) != nil
            try Self.guardStoryboardDecision(
                dialog,
                hasStoryboard: hasStoryboard,
                creationPath: try effectiveStoryboardCreationPath(dataRoot: dataRoot),
                inputReceived: storyboardInputReceived
            )
        default:
            if dialog.workflowDecision != nil {
                throw ToolError(
                    "The declared workflow decision is not valid during \(PhaseDisplay.label(phase))."
                )
            }
        }
    }

    /// The answered path or recorded variants survive a relaunch, so the path is not asked again.
    private func effectiveTreatmentCreationPath(variants: TreatmentVariants?, dataRoot: URL) throws -> TreatmentCreationPath? {
        if let treatmentCreationPath { return treatmentCreationPath }
        if let answer = try PhaseDecisionLedger.current(phase: "treatment", dataRoot: dataRoot)
            .first(where: { $0.sectionID == "treatment_path" }) {
            switch answer.selectedOptionIDs {
            case ["agent_proposal"]: return .agentProposal
            case ["user_supplied"]: return .userSupplied
            case []: return .custom
            default: break
            }
        }
        return variants == nil ? nil : .agentProposal
    }

    /// The answered Storyboard mode survives a relaunch, so a saved sequences card can still be sent.
    private func effectiveStoryboardCreationPath(dataRoot: URL) throws -> StoryboardCreationPath? {
        if let storyboardCreationPath { return storyboardCreationPath }
        return Self.storyboardCreationPath(answers: try PhaseDecisionLedger.current(phase: "storyboard", dataRoot: dataRoot))
    }

    static func storyboardCreationPath(answers: [PhaseDecisionLedger.Answer]) -> StoryboardCreationPath? {
        guard let answer = answers.first(where: { $0.sectionID == "storyboard_mode" }) else { return nil }
        switch answer.selectedOptionIDs {
        case ["agent_created"]: return .agentCreated
        case ["user_supplied"]: return .userSupplied
        case []: return answer.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .custom
        default: return nil
        }
    }

    /// Keeps a clarification answer with its open production phase.
    func recordPhaseAnswer(_ dialog: AgentDialog, result: AgentDialogResult, editor: EditorViewModel) throws {
        guard dialog.purpose == .chatClarification,
              let dataRoot = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return }
        let prepared = try PipelinePhaseAccess.prepare(
            dataRoot: dataRoot,
            declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract
        )
        guard let contract = prepared.contract,
              prepared.packName == "musicvideo" || contract.manifest.contractID == "core.production.v2",
              let phase = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: prepared.order).nextPhase else { return }
        if let key = editor.openWorkingCopyKey { try ProjectWorkingCopy.markDirty(key: key) }
        try PhaseDecisionLedger.record(dialog, result: result, phase: phase, dataRoot: dataRoot)
        editor.onPipelineChanged?()
    }

    func guardStoryVariants(editor: EditorViewModel, dataRoot: URL) throws {
        let prepared = try PipelinePhaseAccess.prepare(
            dataRoot: dataRoot,
            declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract
        )
        guard let contract = prepared.contract,
              prepared.packName == "musicvideo" || contract.manifest.contractID == "core.production.v2" else {
            throw ToolError("Story variants belong to the Treatment phase of a production workflow.")
        }
        if let running = editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: dataRoot) {
            throw ToolError("Wait for \(PhaseDisplay.label(running)) to finish before recording story variants.")
        }
        let snapshot = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: prepared.order)
        guard snapshot.nextPhase == "treatment" else {
            throw ToolError("Story variants can be recorded only during Treatment.")
        }
        guard TreatmentStore.versions(dataRoot: dataRoot).isEmpty else {
            throw ToolError("A treatment already exists. Offer continue, revise, or restart instead of new variants.")
        }
        switch try effectiveTreatmentCreationPath(variants: try TreatmentVariants.load(dataRoot: dataRoot), dataRoot: dataRoot) {
        case .agentProposal, .custom: return
        case .userSupplied: throw ToolError("The user supplies this treatment; do not propose variants.")
        case nil: throw ToolError("Present the Treatment path choice with workflowDecision=treatment_path before recording variants.")
        }
    }

    func recordAgentDecision(
        _ dialog: AgentDialog,
        result: AgentDialogResult,
        selectedOptionIDs: [String: Set<String>]
    ) throws {
        switch dialog.workflowDecision {
        case .treatmentPath:
            treatmentCreationPath = try Self.resolveTreatmentCreationPath(
                dialog,
                result: result,
                selectedOptionIDs: selectedOptionIDs
            )
        case .storyboardMode:
            storyboardCreationPath = try Self.resolveStoryboardCreationPath(
                dialog,
                result: result,
                selectedOptionIDs: selectedOptionIDs
            )
            storyboardInputReceived = false
        case .storyboardInput:
            try Self.validateStoryboardInputDialog(dialog)
            // Cards saved by Build 180 carry the sequences in their single text field.
            let sequences = dialog.sections.isEmpty ? result.direction : dialog.sections.first.flatMap { result.customValues[$0.id] } ?? ""
            guard !sequences.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolError("Paste the Storyboard sequences before continuing.")
            }
            storyboardInputReceived = true
        default:
            return
        }
    }

    static func resolveTreatmentCreationPath(
        _ dialog: AgentDialog,
        result: AgentDialogResult,
        selectedOptionIDs: [String: Set<String>]
    ) throws -> TreatmentCreationPath {
        try validateTreatmentPathDialog(dialog)
        let explicit = selectedOptionIDs["treatment_path"] ?? []
        let selected: Set<String>
        if explicit.isEmpty {
            let labels = Set(result.labels("treatment_path"))
            guard let section = dialog.sections.first,
                  case .choices(let options, _) = section.kind else {
                throw ToolError("Choose how the Treatment should be created.")
            }
            selected = Set(options.filter { labels.contains($0.label) }.map(\.id))
        } else {
            selected = explicit
        }
        if selected == ["agent_proposal"] {
            return .agentProposal
        } else if selected == ["user_supplied"] {
            return .userSupplied
        } else if selected.isEmpty,
                  result.customValues["treatment_path"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return .custom
        } else {
            throw ToolError("Choose one Treatment path before continuing.")
        }
    }

    static func validateTreatmentPathDialog(_ dialog: AgentDialog) throws {
        guard dialog.workflowDecision == .treatmentPath,
              dialog.fileIntake == nil,
              dialog.textField == nil,
              dialog.sections.count == 1,
              let section = dialog.sections.first,
              section.id == "treatment_path",
              section.allowsCustom,
              case .choices(let options, let multiSelect) = section.kind,
              !multiSelect,
              options.map(\.id) == ["agent_proposal", "user_supplied"] else {
            throw ToolError(
                "The Treatment path dialog must contain one single-select treatment_path section with agent_proposal first, user_supplied second, and Other enabled; it must not request text or a file."
            )
        }
    }

    static func resolveStoryboardCreationPath(
        _ dialog: AgentDialog,
        result: AgentDialogResult,
        selectedOptionIDs: [String: Set<String>]
    ) throws -> StoryboardCreationPath {
        try validateStoryboardModeDialog(dialog)
        let explicit = selectedOptionIDs["storyboard_mode"] ?? []
        let selected: Set<String>
        if explicit.isEmpty {
            let labels = Set(result.labels("storyboard_mode"))
            guard let section = dialog.sections.first,
                  case .choices(let options, _) = section.kind else {
                throw ToolError("Choose how the Storyboard should be created.")
            }
            selected = Set(options.filter { labels.contains($0.label) }.map(\.id))
        } else {
            selected = explicit
        }
        if selected == ["agent_created"] {
            return .agentCreated
        } else if selected == ["user_supplied"] {
            return .userSupplied
        } else if selected.isEmpty,
                  result.customValues["storyboard_mode"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return .custom
        } else {
            throw ToolError("Choose one Storyboard mode before continuing.")
        }
    }

    static func validateStoryboardModeDialog(_ dialog: AgentDialog) throws {
        guard dialog.workflowDecision == .storyboardMode,
              dialog.fileIntake == nil,
              dialog.textField == nil,
              dialog.sections.count == 1,
              let section = dialog.sections.first,
              section.id == "storyboard_mode",
              section.allowsCustom,
              case .choices(let options, let multiSelect) = section.kind,
              !multiSelect,
              options.map(\.id) == ["agent_created", "user_supplied"] else {
            throw ToolError(
                "The Storyboard mode dialog must contain one single-select storyboard_mode section with agent_created first, user_supplied second, and Other enabled; it must not request text or a file."
            )
        }
    }

    static func guardStoryboardDecision(
        _ dialog: AgentDialog,
        hasStoryboard: Bool,
        creationPath: StoryboardCreationPath?,
        inputReceived: Bool
    ) throws {
        if hasStoryboard {
            throw ToolError(
                "A storyboard already exists. Show storyboard/current.yaml and call approve_gate. "
                    + "Revise it only from an explicit user instruction; do not present a resume, "
                    + "scope, granularity, sheet-count, or recovery dialog."
            )
        }
        guard let creationPath else {
            guard dialog.workflowDecision == .storyboardMode else {
                throw ToolError(
                    "Before creating the first storyboard, present the Storyboard mode choice with workflowDecision=storyboard_mode: agent_created first (recommended), then user_supplied, with Other enabled."
                )
            }
            try validateStoryboardModeDialog(dialog)
            return
        }
        switch creationPath {
        case .agentCreated, .custom:
            throw ToolError(
                "The Storyboard creation path is already set. Derive step count, framing, "
                    + "reference demand, and Bible sheet demand from approved project truth; "
                    + "write the storyboard without another user decision."
            )
        case .userSupplied:
            guard !inputReceived else {
                throw ToolError(
                    "The user's Storyboard sequences are already supplied. Validate and write them "
                        + "without another dialog."
                )
            }
            try validateStoryboardInputDialog(dialog)
        }
    }

    static func validateStoryboardInputDialog(_ dialog: AgentDialog) throws {
        if dialog.workflowDecision == .storyboardInput, dialog.fileIntake == nil, dialog.sections.isEmpty,
           dialog.textField?.multiline == true { return }
        guard dialog.workflowDecision == .storyboardInput,
              dialog.fileIntake == nil,
              dialog.sections.count == 1,
              let section = dialog.sections.first,
              section.required,
              case .text(multiline: true, offersProposals: false) = section.kind else {
            throw ToolError(
                "After user_supplied, request the sequences once with workflowDecision=storyboard_input and one required multiline text section without offersProposals; do not add choices or file intake."
            )
        }
    }

    func recordPhaseMutation(
        phase: String,
        dataRoot: URL,
        captureLineage: Bool = true,
        declaredPack: String? = nil,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?
    ) async throws {
        try await Task.detached(priority: .utility) {
            try PipelinePhaseMutationRecorder.record(
                phase: phase,
                dataRoot: dataRoot,
                captureLineage: captureLineage,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
        }.value
    }

    private func intakeGateRequirement(phase: String, dataRoot: URL, binding: ProjectPackBinding?,
                                       registry: EngineRegistry) throws -> EngineRegistry.GateRequirement? {
        if let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot,
            expectedPack: binding, expectedProductionContract: nil), workflow.isProductionV2 {
            return try PhaseContractRuntime.gateRequirement(workflow: workflow, phase: phase, registry: registry)
        }
        return try PhaseContractRuntime.gateRequirement(activePack: binding?.id, phase: phase, registry: registry)
    }

    private func loadContext(dataRoot: URL, packName: String, expectedBinding: ProjectPackBinding? = nil) throws -> Context {
        guard let pack = PackCatalog.pack(named: packName) else {
            throw ToolError(
                "The \(packName) workflow is not loaded. Reopen the project before continuing."
            )
        }
        let prepared: PipelinePhaseAccess.Prepared
        do {
            if let expectedBinding,
               let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: expectedBinding,
                    expectedProductionContract: nil), workflow.isProductionV2 {
                prepared = try PipelinePhaseAccess.prepare(workflow: workflow)
            } else {
                prepared = try PipelinePhaseAccess.prepare(packName: packName)
            }
        } catch {
            throw ToolError(error.localizedDescription)
        }
        guard let manifest = prepared.manifest else {
            throw ToolError(
                "The \(packName) workflow has no readable hard-step manifest."
            )
        }
        guard let contract = prepared.contract else {
            throw ToolError(
                "The \(packName) workflow has no resolved phase contract."
            )
        }
        let snapshot: ProjectStateBuilder.ProjectState
        do {
            snapshot = try ProjectStateBuilder.buildSnapshot(
                dataRoot: dataRoot,
                order: prepared.order
            )
        } catch {
            throw ToolError(
                "The pipeline state is unreadable. Repair or restore the project before continuing: \(error)"
            )
        }
        return Context(
            dataRoot: dataRoot,
            packName: packName,
            pack: pack,
            contract: contract,
            manifest: manifest,
            snapshot: snapshot
        )
    }

    private func loadGates(dataRoot: URL) throws -> Gates {
        do {
            return try YAMLArtifactStore(dataRoot: dataRoot).load(
                Gates.self,
                at: PipelineLayout.gatesFile
            )
        } catch {
            throw ToolError(
                "Couldn't read gates.yaml. Repair or restore the project before continuing: \(error)"
            )
        }
    }

    private func resolvedPack(
        dataRoot: URL,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding?,
        declaredProductionContract: HostProductionContractBinding?,
        requireMutationBinding: Bool = true
    ) throws -> String? {
        do {
            if requireMutationBinding {
                return try ProjectPackGate.requireLiveMutation(
                    projectURL: FrameInventory.projectHome(of: dataRoot),
                    declaredPack: declaredPack,
                    declaredBinding: declaredBinding,
                    declaredProductionContract: declaredProductionContract
                )
            }
            return try ProjectPluginSettings.resolvedPlugin(
                projectURL: FrameInventory.projectHome(of: dataRoot),
                declaredPack: declaredPack
            )
        } catch {
            throw ToolError(error.localizedDescription, kind: .reopenProject)
        }
    }

    private func present(
        _ step: HardStep,
        isRepeat: Bool,
        itemNumber: Int? = nil,
        dataRoot: URL,
        editor: EditorViewModel
    ) -> String? {
        let fingerprint = IntakeSatisfaction.fingerprint(step.kind, dataRoot: dataRoot)
        let resolvedItemNumber = step.repeatable ? (itemNumber ?? fingerprint + 1) : nil
        let dialog = AgentDialog(
            hardStep: step,
            isRepeat: isRepeat,
            itemNumber: resolvedItemNumber
        )
        offered = OfferedIntake(
            step: step,
            isRepeat: isRepeat,
            itemNumber: resolvedItemNumber,
            dialogID: dialog.id
        )
        do {
            try editor.agentService.presentDialog(dialog, intakeKey: WorkflowIntakeDraftKey(
                packBinding: editor.declaredPluginBinding,
                phase: step.phase, stepID: step.id, itemNumber: resolvedItemNumber,
                fingerprint: fingerprint, isRepeat: isRepeat
            ))
            return nil
        } catch {
            offered = nil
            return error.localizedDescription
        }
    }
}

extension AgentDialog {
    init(hardStep step: HardStep, isRepeat: Bool, itemNumber: Int? = nil) {
        let fallbackItemTitle: String?
        let fallbackDoneLabel: String?
        switch step.kind {
        case .character:
            fallbackItemTitle = "Prepared character"
            fallbackDoneLabel = "Done"
        case .location:
            fallbackItemTitle = "Prepared location"
            fallbackDoneLabel = "Done"
        default:
            fallbackItemTitle = nil
            fallbackDoneLabel = nil
        }
        let resolvedItemNumber = step.repeatable
            ? max(itemNumber ?? (isRepeat ? 2 : 1), 1)
            : nil
        let resolvedTitle = resolvedItemNumber.flatMap { number in
            (step.itemTitle ?? fallbackItemTitle).map { "\($0) \(number)" }
        } ?? step.title
        let completionLabel: String?
        if step.required {
            completionLabel = nil
        } else if step.repeatable {
            completionLabel = isRepeat
                ? (step.doneLabel ?? fallbackDoneLabel ?? "Done")
                : (step.skipLabel ?? "Skip")
        } else {
            completionLabel = step.skipLabel
        }
        self.init(
            id: "hardstep.\(step.id).\(UUID().uuidString)",
            title: resolvedTitle,
            symbol: step.symbol,
            intro: isRepeat ? (step.addAnotherLabel ?? step.intro) : step.intro,
            costHint: nil,
            confirmLabel: step.confirmLabel,
            textField: step.textField,
            sections: [],
            fileIntake: FileIntake(
                accept: step.accept,
                prompt: step.prompt,
                allowsMultiple: step.multiple,
                attachAs: step.attachAs,
                namePrompt: step.namePrompt,
                required: step.required,
                completionLabel: completionLabel,
                addFileLabel: step.addFileLabel ?? (fallbackItemTitle == nil ? nil : "Add another image…")
            ),
            purpose: .workflowIntake
        )
    }
}
