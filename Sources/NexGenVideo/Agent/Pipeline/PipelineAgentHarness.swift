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
            if step.kind == .script, step.phase == "brief", let workflowID {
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
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?
    ) throws -> Prepared {
        guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract) else {
            return Prepared(packName: nil, contract: nil, order: ProductionWorkflowV2.corePhases, manifest: nil)
        }
        return try prepare(workflow: workflow)
    }

    static func prepare(workflow: HostWorkflowKey) throws -> Prepared {
        let contract = try PhaseContractRuntime.contract(workflow: workflow)
        return Prepared(packName: workflow.packID, contract: contract, order: contract.order, manifest: contract.hardSteps)
    }

    static func requireCurrentPhaseAndIntake(
        _ phase: String,
        dataRoot: URL,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?
    ) throws {
        try requireCurrentPhaseAndIntake(
            phase,
            dataRoot: dataRoot,
            prepared: prepare(
                dataRoot: dataRoot,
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
        guard let contract = prepared.contract, let manifest = prepared.manifest else { return }
        let packName = prepared.packName ?? "Core production"
        guard prepared.order.contains(phase) else {
            throw GateBlocked(
                "The \(packName) workflow has no registered phase named \"\(phase)\"."
            )
        }
        try requireCurrentPhase(phase, dataRoot: dataRoot, order: prepared.order)
        guard let step = IntakePlanner.next(
            manifest.steps(for: phase),
            dataRoot: dataRoot,
            ledger: IntakeLedger.load(dataRoot: dataRoot),
            workflowID: contract.manifest.contractID
        ) else { return }
        throw GateBlocked(
            "Complete the host-owned \(step.title) card before working on \(PhaseDisplay.label(phase))."
        )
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
                "The pipeline state is unreadable. Repair or restore the project before continuing: \(error.agentMessage)"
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
        let contract: ResolvedPhaseContract
        let manifest: HardStepManifest
        let phase: String?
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
    private(set) var bibleCheck: ApprovedBibleCheck?
    private let bibleDigests = FileDigestReadinessCache(capacity: 4096)

    func reset() {
        bibleCheck = nil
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
        ), let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot,
            expectedPack: editor.declaredPluginBinding, expectedProductionContract: editor.declaredProductionContract) else {
            throw ToolError("The workflow contract is unavailable. Reopen the project and try again.")
        }
        let context = try loadContext(dataRoot: dataRoot, workflow: workflow)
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
                    requirement: try PhaseContractRuntime.gateRequirement(workflow: workflow, phase: prior, registry: registry)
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
            guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot,
                expectedPack: editor.declaredPluginBinding, expectedProductionContract: editor.declaredProductionContract) else {
                return Reconciliation(isReady: true, agentPrompt: nil, failure: nil)
            }
            if workflow.packID == nil {
                let runtime = try runtimeContext(dataRoot: dataRoot, declaredBinding: nil,
                    declaredProductionContract: editor.declaredProductionContract,
                    videoModel: editor.projectModelPreferences.shotVideoModelID)
                if runtime.currentPhase == "brief",
                   try PipelineStorySourceWriter.confirmedSelection(dataRoot: dataRoot, workflowID: workflow.contractID) == nil {
                    return .blocked
                }
                return Reconciliation(isReady: true, agentPrompt: runtime.instructions, failure: nil)
            }
            _ = try resolvedPack(
                dataRoot: dataRoot,
                declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding,
                declaredProductionContract: editor.declaredProductionContract
            )
            context = try loadContext(dataRoot: dataRoot, workflow: workflow)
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
                prompt = try runtimeContext(dataRoot: dataRoot, declaredBinding: editor.declaredPluginBinding,
                    declaredProductionContract: editor.declaredProductionContract,
                    videoModel: editor.projectModelPreferences.shotVideoModelID).instructions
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
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?
    ) throws {
        guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract) else {
            throw ToolError("This project has no production pipeline. Start a production in the app first.")
        }
        try guardPhaseWork(tool: tool, phase: phase, dataRoot: dataRoot, workflow: workflow)
    }

    /// `confirmed` is a Bible check the same step just prepared; without it the guard confirms by itself that nothing changed.
    func guardCurrentPhaseWork(
        tool: ToolName,
        dataRoot: URL,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?,
        confirmed: ApprovedBibleCheck? = nil
    ) throws -> String? {
        guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract) else { return nil }
        let contract = try PhaseContractRuntime.contract(workflow: workflow)
        let state = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: contract.order)
        guard let phase = state.nextPhase else {
            guard contract.allowsPostPipeline(tool) else { throw ToolError("Explicitly rewind the phase that owns this work first.") }
            return nil
        }
        try ProductionBibleGate.require(tool: tool, phase: phase, order: contract.order, dataRoot: dataRoot)
        try guardPhaseWork(tool: nil, phase: phase, dataRoot: dataRoot, workflow: workflow,
            bibleAsApproved: Self.needsApprovedBible(tool, phase: phase), confirmed: confirmed)
        guard contract.allowsSupporting(tool, phase: phase) else {
            throw ToolError("\(tool.rawValue) is unavailable in the current production phase.")
        }
        return phase
    }

    private static func needsApprovedBible(_ tool: ToolName, phase: String) -> Bool {
        phase == "shotlist" && ProductionWorkflowV2.sketchPassTools.contains(tool.rawValue)
    }

    /// Checks the Bible away from the main actor before a sketch step asks for it: an unchanged one by file stamps, a changed one
    /// in full. Throws what the check found. Nil when the step does not rely on the approved Bible or its files cannot be watched.
    @discardableResult
    func prepareApprovedBible(
        tool: ToolName,
        dataRoot: URL,
        declaredBinding: ProjectPackBinding?,
        declaredProductionContract: HostProductionContractBinding?
    ) async throws -> ApprovedBibleCheck? {
        guard let workflow = try? PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
                expectedProductionContract: declaredProductionContract),
              let contract = try? PhaseContractRuntime.contract(workflow: workflow),
              let phase = try? ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: contract.order).nextPhase,
              Self.needsApprovedBible(tool, phase: phase) else { return nil }
        let scope = ApprovedBibleCheck.Scope(dataRoot: dataRoot, workflow: workflow, asApproved: true)
        let previous = bibleCheck, digests = bibleDigests
        let result = await Task.detached(priority: .userInitiated) { () throws -> ApprovedBibleCheck? in
            if let previous, previous.holds(for: scope) { return previous }
            return try ApprovedBibleCheck.run(scope, digests: digests)
        }.result
        bibleCheck = nil
        try refusing(as: .reviewChangedSource) { bibleCheck = try result.get() }
        return bibleCheck
    }

    private func requireBible(_ scope: ApprovedBibleCheck.Scope, confirmed: ApprovedBibleCheck?) throws {
        if let confirmed, confirmed.covers(scope) { return }
        if let bibleCheck, bibleCheck.holds(for: scope) { return }
        bibleCheck = nil
        bibleCheck = try ApprovedBibleCheck.run(scope, digests: bibleDigests)
    }

    private func guardPhaseWork(tool: ToolName?, phase: String, dataRoot: URL, workflow: HostWorkflowKey,
                                bibleAsApproved: Bool = false, confirmed: ApprovedBibleCheck? = nil) throws {
        let prepared = try PipelinePhaseAccess.prepare(workflow: workflow)
        try refusing(as: .agentCorrection) {
            try PipelinePhaseAccess.requireCurrentPhaseAndIntake(phase, dataRoot: dataRoot, prepared: prepared)
        }
        guard let contract = prepared.contract else { throw PhaseContractError.unavailable(workflow.contractID) }
        if let tool, !contract.allowsPhaseBound(tool, phase: phase) {
            throw ToolError("\(tool.rawValue) is outside the exact current production contract.")
        }
        let gates = try loadGates(dataRoot: dataRoot)
        try refusing(as: .reviewChangedSource) {
            try GateGuard.requirePriorApproved(gates, order: contract.order, phase: phase)
            if let index = contract.order.firstIndex(of: phase), index > 0 {
                let prior = contract.order[index - 1]
                if prior == "bible" {
                    try requireBible(.init(dataRoot: dataRoot, workflow: workflow, asApproved: bibleAsApproved), confirmed: confirmed)
                } else {
                    let registry = PackCatalog.registry(activePack: workflow.packID)
                    try GateGuard.checkApprovable(phase: prior, dataRoot: dataRoot,
                        requirement: PhaseContractRuntime.gateRequirement(workflow: workflow, phase: prior, registry: registry))
                }
            }
        }
    }

    /// A refusal tells the host whether the agent corrects its call or the user reviews an earlier phase.
    private func refusing(as kind: ToolFailureKind, _ check: () throws -> Void) throws {
        do { try check() } catch let error as ToolError where error.kind != .agentCorrection { throw error } catch {
            throw ToolError(error.localizedDescription, kind: kind)
        }
    }

    func runtimeContext(
        dataRoot: URL,
        declaredBinding: ProjectPackBinding?,
        declaredProductionContract: HostProductionContractBinding?,
        videoModel: String? = nil,
        timeline: Timeline? = nil,
        resolver: MediaResolver? = nil,
        preparedProduction: PipelineProductionRuntimeContext.Prepared? = nil
    ) throws -> RuntimeContext {
        guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract) else {
            return RuntimeContext(packID: nil, currentPhase: nil, instructions: nil)
        }
        let contract = try PhaseContractRuntime.contract(workflow: workflow)
        let snapshot = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: contract.order)
        let instructions: String?
        if let preparedProduction {
            try preparedProduction.requireCurrent(dataRoot: dataRoot, workflow: workflow, phase: snapshot.nextPhase)
            instructions = preparedProduction.instructions
        } else {
            instructions = try snapshot.nextPhase.map {
                try PipelineProductionRuntimeContext.instructions(dataRoot: dataRoot, workflow: workflow,
                    phase: $0, videoModel: videoModel, timeline: timeline, resolver: resolver)
            }
        }
        return RuntimeContext(packID: workflow.packID, currentPhase: snapshot.nextPhase, instructions: instructions)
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
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract
        )
        if dialog.workflowDecision == .scenePlanWaiver, prepared.contract == nil {
            throw ToolError("The scene continuity plan belongs to a production workflow.")
        }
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
        if dialog.workflowDecision == .scenePlanWaiver {
            try PipelineScenePlanWaiver.guardPresentation(dialog, phase: phase, dataRoot: dataRoot)
            return
        }
        guard prepared.packName == "musicvideo" || contract.manifest.contractID == "core.production.v2" else { return }
        if phase == "brief", dialog.purpose == .chatClarification, dialog.workflowDecision == nil,
           let answered = PhaseDecisionLedger.repeated(dialog, in: try PhaseDecisionLedger.current(phase: phase, dataRoot: dataRoot)) {
            throw ToolError(
                "Already answered in \(PhaseDisplay.label(phase)): “\(answered.question)” = \(answered.answer). Use this answer and do not ask it again; when the user asks to change it, take the new value from their message."
            )
        }
        if dialog.purpose == .chatClarification, dialog.workflowDecision == nil, Self.offersBareCandidates(dialog) {
            throw ToolError(
                "The options only name candidates; the user cannot see what they stand for. The card shows each option's shortLabel, or its label up to a dash. Say there what it shows or decides, or give each option its mediaRef. Story variants belong in the Treatment workspace: record them with record_story_variants, then ask with workflowDecision=treatment_variant."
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
                .analysisTrackReplacement,
            ]
            guard dialog.workflowDecision.map(analysisDecisions.contains) == true else {
                throw ToolError(
                    "Audio Analysis accepts only its bounded tempo or track-replacement dialog. Never ask whether the interpretation is right: approve_gate asks that. Do not ask about story, identity, style, or later phases yet."
                )
            }
            try guardPhaseWork(
                phase: phase,
                dataRoot: dataRoot,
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
            let hasTreatment = try !TreatmentStore.checkedVersions(dataRoot: dataRoot).isEmpty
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
            if dialog.workflowDecision == .treatmentPath, creationPath == .custom {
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
            try Self.guardTreatmentText(dialog, creationPath: creationPath)
            if creationPath != .userSupplied, dialog.sections.contains(where: {
                if case .choices = $0.kind { return true }
                return false
            }) {
                throw ToolError(
                    "Choices between story candidates belong in the Treatment workspace. Record them with record_story_variants, then ask with workflowDecision=treatment_variant; do not offer story content as bare labels."
                )
            }
        case "storyboard":
            let path = StoryboardV2.currentPath
            if FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) {
                _ = try ProjectLocalFile.resolve(path, dataRoot: dataRoot)
                _ = try YAMLArtifactStore(dataRoot: dataRoot).load(StoryboardV2.self, at: path)
                throw ToolError("A Storyboard already exists. Show its current native workspace and request its approval once this workflow's Storyboard requirements are met. Revise it only from an explicit user instruction.")
            }
            try Self.guardStoryboardDecision(dialog, creationPath: try effectiveStoryboardCreationPath(dataRoot: dataRoot),
                inputReceived: storyboardInputReceived)
        default:
            if dialog.workflowDecision != nil {
                throw ToolError(
                    "The declared workflow decision is not valid during \(PhaseDisplay.label(phase))."
                )
            }
        }
    }

    /// Only the user's explicit choice to write the treatment opens a card for text or a file.
    static func guardTreatmentText(_ dialog: AgentDialog, creationPath: TreatmentCreationPath?) throws {
        guard dialog.fileIntake != nil || dialog.requestsText else { return }
        switch creationPath {
        case .userSupplied: return
        case .custom:
            throw ToolError(
                "The user answered the Treatment path in their own words. If they want you to write it, record 2–3 variants with record_story_variants. If their words leave it open, ask again with workflowDecision=treatment_path. Never request treatment text or a file before the user chose to write it."
            )
        case .agentProposal, nil:
            throw ToolError(
                "The user chose that you write the treatment. That choice alone is enough: create 2–3 variants from the approved project truth and record them with record_story_variants. Never ask for the user's treatment, a story text or a file, whatever the field is called."
            )
        }
    }

    /// Options such as "Variant A" or "B · Prisoner" name a draft without saying what it is. The card shows the short label.
    static func offersBareCandidates(_ dialog: AgentDialog) -> Bool {
        dialog.sections.contains { section in
            guard case .choices(let options, _) = section.kind else { return false }
            return options.filter { option in
                option.mediaRef == nil && option.rangeRef == nil
                    && [option.label, option.shortLabel].contains { text in
                        bareCandidateLabels.contains { text.range(of: $0, options: .regularExpression) != nil }
                    }
            }.count > 1
        }
    }

    private static let bareCandidateLabels = [
        #"(?i)^\s*(?:the\s+)?(?:story\s+)?(?:variant|option|draft|concept|proposal|idea|treatment|story|variante|entwurf|konzept|vorschlag|idee)\s*#?\s*(?:[a-h]|\d{1,2}|one|two|three|four)\s*$"#,
        #"(?i)^\s*[a-h]\s*$"#,
        #"(?i)^\s*(?:(?:variant|option|draft|concept|proposal|idea|treatment|story|variante|entwurf|konzept|vorschlag|idee)\s+)?(?:[a-h]|\d{1,2})(?:\s*·\s*|\s*[:.)]\s+|\s+[-–—]\s+)(?!\d)\S+(?:\s+\S+)?\s*$"#,
    ]

    /// The answered path or recorded variants survive a relaunch, so the path is not asked again.
    private func effectiveTreatmentCreationPath(variants: TreatmentVariants?, dataRoot: URL) throws -> TreatmentCreationPath? {
        let path = try treatmentCreationPath ?? Self.treatmentCreationPath(
            answers: PhaseDecisionLedger.current(phase: "treatment", dataRoot: dataRoot))
        // Recorded variants settle an answer in the user's own words.
        if variants != nil, path == nil || path == .custom { return .agentProposal }
        return path
    }

    static func treatmentCreationPath(answers: [PhaseDecisionLedger.Answer]) -> TreatmentCreationPath? {
        guard let answer = answers.last(where: { $0.sectionID == "treatment_path" }) else { return nil }
        switch answer.selectedOptionIDs {
        case ["agent_proposal"]: return .agentProposal
        case ["user_supplied"]: return .userSupplied
        case []:
            // Older answers kept only the label.
            if answer.answer == AgentDialog.treatmentPathLabels["agent_proposal"] { return .agentProposal }
            return answer.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .custom
        default: return nil
        }
    }

    /// The recorded path of the open Treatment, as the workspace shows it; nil once a treatment exists or none is recorded.
    func openTreatmentPath(dataRoot: URL) throws -> TreatmentCreationPath? {
        guard try TreatmentStore.checkedVersions(dataRoot: dataRoot).isEmpty else { return nil }
        return try effectiveTreatmentCreationPath(variants: TreatmentVariants.load(dataRoot: dataRoot), dataRoot: dataRoot)
    }

    /// The first treatment follows the user's recorded answers: their own text, or the story variant they chose.
    func guardFirstTreatment(origin: TreatmentOrigin, dataRoot: URL) throws {
        guard try TreatmentStore.checkedVersions(dataRoot: dataRoot).isEmpty else { return }
        let variants = try TreatmentVariants.load(dataRoot: dataRoot)
        let usersText = origin == .userSupplied || origin == .userRevision
        switch try effectiveTreatmentCreationPath(variants: variants, dataRoot: dataRoot) {
        case nil:
            throw ToolError("The user has not chosen who writes the treatment. Present show_dialog with workflowDecision=treatment_path first.")
        case .userSupplied:
            guard usersText else {
                throw ToolError("The user chose to write the treatment. Write their text with origin user_supplied, or stop and wait for it.")
            }
        case .agentProposal, .custom:
            guard !usersText else {
                throw ToolError("The user did not choose to write the treatment. Use origin agent_proposal after they chose a story variant.")
            }
            guard let variants else {
                throw ToolError("Record 2–3 story variants with record_story_variants, then ask with workflowDecision=treatment_variant before writing the treatment.")
            }
            guard variants.isChosen(in: try PhaseDecisionLedger.current(phase: "treatment", dataRoot: dataRoot)) else {
                throw ToolError("The user has not chosen one of the recorded story variants. Ask with workflowDecision=treatment_variant, then write the chosen one.")
            }
        }
    }

    /// The user hands the writing to the AI in the Treatment workspace, whatever path was recorded before.
    func chooseAgentTreatment(editor: EditorViewModel) throws {
        let labels = AgentDialog.treatmentPathLabels
        let options = ["agent_proposal", "user_supplied"].map { AgentDialog.Choice(id: $0, label: labels[$0] ?? $0) }
        let dialog = AgentDialog(id: UUID().uuidString, title: "", symbol: "film", intro: nil, costHint: nil, confirmLabel: "",
            textField: nil, sections: [.init(id: "treatment_path", label: "", kind: .choices(options: options, multiSelect: false),
                allowsCustom: true)], workflowDecision: .treatmentPath).withHostWording
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              try ProjectStateBuilder.buildSnapshot(dataRoot: root, order: PipelinePhaseAccess.prepare(dataRoot: root,
                declaredBinding: editor.declaredPluginBinding,
                declaredProductionContract: editor.declaredProductionContract).order).nextPhase == "treatment",
              try TreatmentStore.checkedVersions(dataRoot: root).isEmpty else {
            throw ToolError("This Treatment is no longer waiting for a writer.")
        }
        let result = AgentDialogResult(selectedLabels: ["treatment_path": [labels["agent_proposal"] ?? "agent_proposal"]],
            toggles: [:], direction: "", selectedOptionIDs: ["treatment_path": ["agent_proposal"]])
        try recordPhaseAnswer(dialog, result: result, editor: editor)
        treatmentCreationPath = .agentProposal
    }

    /// Closing a Treatment card never turns into a request for the user's text in the chat.
    func treatmentDismissal(_ dialog: AgentDialog, editor: EditorViewModel) -> String? {
        guard dialog.purpose == .chatClarification, editor.projectState?.nextPhaseName == "treatment",
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              (try? TreatmentStore.checkedVersions(dataRoot: root))?.isEmpty == true else { return nil }
        let asksForTreatment = dialog.fileIntake != nil || dialog.requestsText
        guard dialog.workflowDecision == .treatmentPath
            || (dialog.workflowDecision == nil && asksForTreatment && (try? openTreatmentPath(dataRoot: root)) == .userSupplied) else { return nil }
        return "The user closed the \u{201C}\(dialog.title)\u{201D} card without answering. Do not ask for a treatment, a story text or a file in the chat. The Treatment workspace offers Let AI Write It. Stop and wait for the user."
    }

    /// The answered Storyboard mode survives a relaunch, so a saved sequences card can still be sent.
    private func effectiveStoryboardCreationPath(dataRoot: URL) throws -> StoryboardCreationPath? {
        if let storyboardCreationPath { return storyboardCreationPath }
        return Self.storyboardCreationPath(answers: try PhaseDecisionLedger.current(phase: "storyboard", dataRoot: dataRoot))
    }

    static func storyboardCreationPath(answers: [PhaseDecisionLedger.Answer]) -> StoryboardCreationPath? {
        guard let answer = answers.last(where: { $0.sectionID == "storyboard_mode" }) else { return nil }
        switch answer.selectedOptionIDs {
        case ["agent_created"]: return .agentCreated
        case ["user_supplied"]: return .userSupplied
        case []: return answer.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .custom
        default: return nil
        }
    }

    /// Keeps a clarification answer with its open production phase.
    func recordPhaseAnswer(_ dialog: AgentDialog, result: AgentDialogResult, editor: EditorViewModel) throws {
        if try storePhaseAnswer(dialog, result: result, editor: editor) { editor.onPipelineChanged?() }
    }

    /// Writes the answer without reporting it, for a caller that has more to write. Returns whether this production keeps answers.
    func storePhaseAnswer(_ dialog: AgentDialog, result: AgentDialogResult, editor: EditorViewModel) throws -> Bool {
        guard dialog.purpose == .chatClarification,
              let dataRoot = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return false }
        let prepared = try PipelinePhaseAccess.prepare(
            dataRoot: dataRoot,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract
        )
        guard let contract = prepared.contract,
              prepared.packName == "musicvideo" || contract.manifest.contractID == "core.production.v2",
              let phase = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: prepared.order).nextPhase else { return false }
        if let key = editor.openWorkingCopyKey { try ProjectWorkingCopy.markDirty(key: key) }
        try PhaseDecisionLedger.record(dialog, result: result, phase: phase, dataRoot: dataRoot)
        return true
    }

    /// Returns the format pack of the production the variants belong to.
    func guardStoryVariants(editor: EditorViewModel, dataRoot: URL) throws -> String? {
        let prepared = try PipelinePhaseAccess.prepare(
            dataRoot: dataRoot,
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
        guard try TreatmentStore.checkedVersions(dataRoot: dataRoot).isEmpty else {
            throw ToolError("A treatment already exists. Offer continue, revise, or restart instead of new variants.")
        }
        // Damaged variants do not block the set that replaces them.
        switch try effectiveTreatmentCreationPath(variants: try? TreatmentVariants.load(dataRoot: dataRoot), dataRoot: dataRoot) {
        case .agentProposal, .custom: return prepared.packName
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
        creationPath: StoryboardCreationPath?,
        inputReceived: Bool
    ) throws {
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

    private func loadContext(dataRoot: URL, workflow: HostWorkflowKey) throws -> Context {
        let contract: ResolvedPhaseContract
        do {
            contract = try PhaseContractRuntime.contract(workflow: workflow)
        } catch {
            throw ToolError(error.localizedDescription)
        }
        do {
            let snapshot = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: contract.order)
            return Context(contract: contract, manifest: contract.hardSteps, phase: snapshot.nextPhase)
        } catch {
            throw ToolError(
                "The pipeline state is unreadable. Repair or restore the project before continuing: \(error.agentMessage)"
            )
        }
    }

    private func loadGates(dataRoot: URL) throws -> Gates {
        do {
            return try YAMLArtifactStore(dataRoot: dataRoot).load(
                Gates.self,
                at: PipelineLayout.gatesFile
            )
        } catch {
            throw ToolError(
                "Couldn't read gates.yaml. Repair or restore the project before continuing: \(error.agentMessage)"
            )
        }
    }

    private func resolvedPack(
        dataRoot: URL,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding?,
        declaredProductionContract: HostProductionContractBinding?
    ) throws -> String? {
        do {
            return try ProjectPackGate.requireLiveMutation(
                projectURL: FrameInventory.projectHome(of: dataRoot),
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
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
