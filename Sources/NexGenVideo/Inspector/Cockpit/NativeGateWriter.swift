import Foundation
import NexGenEngine

struct NativeGateApprovalReadiness: Sendable, Equatable {
    let blocker: String?
    var userMessage: String? = nil
    /// What the user must see before approving, e.g. the Script events a Storyboard leaves out.
    var note: String? = nil

    var isReady: Bool { blocker == nil }

    static let ready = NativeGateApprovalReadiness(blocker: nil)

    static func blocked(_ reason: String, userMessage: String? = nil) -> NativeGateApprovalReadiness {
        NativeGateApprovalReadiness(blocker: reason, userMessage: userMessage)
    }

    /// A block caused by a decision the user still owes says which one; the question card replaces this line while it is open.
    func naming(openDecision question: String?) -> NativeGateApprovalReadiness {
        guard !isReady, let question else { return self }
        var named = self
        named.userMessage = "Still to decide: \(question)"
        return named
    }
}

struct NativeGateControlReadiness: Sendable, Equatable {
    let mutations: NativeGateApprovalReadiness
    let approval: NativeGateApprovalReadiness
    var activeOperation: String? = nil
    var artifact: PhaseArtifactReadState = .unknown
}

enum NativeGateApprovalStage: Sendable {
    case phaseAccess, priorApprovals, artifact
}

private struct NativeGateApprovalCheckContext: Sendable {
    let dataRoot: URL
    let phase: String
    let order: [String]
    let phaseAccess: PipelinePhaseAccess.Prepared
    let requirement: EngineRegistry.GateRequirement?
    let workflow: HostWorkflowKey
}

private struct NativeGateResolvedRegistry: Sendable {
    let registry: EngineRegistry
    let workflow: HostWorkflowKey
}

private enum NativeGateApprovalPreparation: Sendable {
    case context(NativeGateApprovalCheckContext?)
    case blocked(NativeGateApprovalReadiness)
}

// Direct, in-process gate mutations for the Pipeline panel — load gates.yaml via the engine, apply
// approve / set_state / rewind, save. No venv, no subprocess, no agent round-trip. Mirrors the
// engine MCP's approve_gate / set_gate_state / rewind, using the same GatesOperations the Python
// module functions wrap.
@MainActor
enum NativeGateWriter {
    nonisolated private static let readinessDigests = FileDigestReadinessCache(capacity: 16_384)

    enum WriteError: LocalizedError, Sendable, Equatable {
        case notInitialized
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .notInitialized:
                "The project pipeline is not initialized."
            case .failed(let message):
                message
            }
        }
    }

    /// Approve `phase` (with optional notes) and persist. Port of `gates.approve` / MCP `approve_gate`.
    /// Enforces the active pack's deterministic hard-gate precondition first — the same guard the agent
    /// tool path uses — so a manual Pipeline-panel approval can't rubber-stamp a phase whose real
    /// artifact is missing. `reviewed` is what the documents held at the user's click; without it, what they hold now.
    static func approve(
        projectDir: URL,
        phase: String,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?,
        editor: EditorViewModel? = nil,
        executionCoordinator: PipelinePhaseRunCoordinator,
        notes: String? = nil,
        reviewed: [String: String]? = nil
    ) async throws {
        try editor?.requireAppliedBriefEdits(phase: phase)
        let lease = try beginGateMutation(
            projectDir: projectDir,
            label: "Approve \(phase)",
            executionCoordinator: executionCoordinator
        )
        defer {
            executionCoordinator.endMutation(
                projectRoot: lease.root,
                id: lease.id
            )
        }
        let reviewed = reviewed ?? (try? PhaseArtifactReadState.contents(phase: phase, dataRoot: lease.root))
        try await requireApprovalReady(
            projectDir: projectDir,
            phase: phase,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract,
            editor: editor,
            executionCoordinator: executionCoordinator,
            mutationID: lease.id
        )
        // The form stays editable while the check runs.
        try editor?.requireAppliedBriefEdits(phase: phase)
        try mutate(
            projectDir: projectDir,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        ) { gates in
            try requireUnchanged(since: reviewed, phase: phase, dataRoot: lease.root)
            GatesOperations.approve(&gates, phase: phase, notes: notes)
        }
    }

    /// The check runs beside the app, so the documents can be replaced meanwhile. An approval covers only what was there at the click.
    private static func requireUnchanged(since reviewed: [String: String]?, phase: String, dataRoot: URL) throws {
        guard let reviewed, (try? PhaseArtifactReadState.contents(phase: phase, dataRoot: dataRoot)) == reviewed else {
            throw WriteError.failed("\(PhaseDisplay.label(phase)) changed during the check. Review it, then approve again.")
        }
    }

    static func controlReadiness(
        projectDir: URL,
        phase: String?,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?,
        editor: EditorViewModel? = nil,
        executionCoordinator: PipelinePhaseRunCoordinator,
        pass: PipelineEvidenceReadPass = PipelineEvidenceReadPass()
    ) async -> NativeGateControlReadiness {
        let started = ContinuousClock.now
        defer {
            if phase == "render" {
                Log.project.notice("render readiness took \(started.duration(to: .now)), evidence checks=\(pass.verifications.values.reduce(0, +))")
            }
        }
        let root: URL
        do {
            guard let resolvedRoot = DataRootResolver.dataRoot(of: projectDir) else {
                throw WriteError.notInitialized
            }
            root = resolvedRoot
        } catch {
            let blocked = NativeGateApprovalReadiness.blocked(
                error.localizedDescription
            )
            return NativeGateControlReadiness(
                mutations: blocked,
                approval: blocked
            )
        }
        if let busy = busyControls(dataRoot: root, executionCoordinator: executionCoordinator) { return busy }
        let resolved: NativeGateResolvedRegistry
        do {
            resolved = try resolvedRegistryContext(
                projectDir: projectDir,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
        } catch {
            let blocked = NativeGateApprovalReadiness.blocked(
                error.localizedDescription
            )
            return NativeGateControlReadiness(
                mutations: blocked,
                approval: blocked
            )
        }
        let approvalContext: NativeGateApprovalPreparation
        if let phase {
            do {
                approvalContext = .context(
                    try approvalCheckContext(
                        dataRoot: root,
                        phase: phase,
                        resolved: resolved
                    )
                )
            } catch {
                approvalContext = .blocked(
                    .blocked(error.localizedDescription)
                )
            }
        } else {
            approvalContext = .context(nil)
        }
        let readiness = await Task.detached(priority: .utility) {
            let gates: Gates
            do {
                gates = try YAMLArtifactStore(
                    dataRoot: root
                ).load(
                    Gates.self,
                    at: PipelineLayout.gatesFile
                )
            } catch {
                let blocked = NativeGateApprovalReadiness.blocked(
                    error.localizedDescription
                )
                return NativeGateControlReadiness(
                    mutations: blocked,
                    approval: blocked
                )
            }
            let approval: NativeGateApprovalReadiness
            switch approvalContext {
            case .context(.some(let context)):
                approval = structuralApprovalReadiness(
                    context: context,
                    gates: gates,
                    pass: pass
                )
            case .context(nil):
                approval = .blocked("Every pipeline phase is already approved.")
            case .blocked(let blocker):
                approval = blocker
            }
            return NativeGateControlReadiness(
                mutations: .ready,
                approval: phase == "treatment" && !approval.isReady
                    ? approval.naming(openDecision: try? TreatmentDocumentReader.openDecision(dataRoot: root)) : approval,
                artifact: phase.map { PhaseArtifactReadState.read(phase: $0, dataRoot: root) } ?? .unknown
            )
        }.value
        if let busy = busyControls(dataRoot: root, executionCoordinator: executionCoordinator) { return busy }
        if readiness.approval.isReady, let phase {
            do {
                try requireBriefResolution(dataRoot: root, phase: phase, editor: editor)
                try await requireLiveAssembly(projectDir: projectDir, phase: phase, editor: editor, pass: pass)
            } catch {
                return NativeGateControlReadiness(mutations: readiness.mutations,
                    approval: .blocked(error.localizedDescription, userMessage: error.localizedDescription), artifact: readiness.artifact)
            }
        }
        if let busy = busyControls(dataRoot: root, executionCoordinator: executionCoordinator) { return busy }
        return readiness
    }

    private static func busyControls(
        dataRoot: URL,
        executionCoordinator: PipelinePhaseRunCoordinator
    ) -> NativeGateControlReadiness? {
        do {
            try requireIdle(dataRoot: dataRoot, executionCoordinator: executionCoordinator)
            return nil
        } catch {
            let blocked = NativeGateApprovalReadiness.blocked(error.localizedDescription)
            return NativeGateControlReadiness(mutations: blocked, approval: blocked,
                activeOperation: executionCoordinator.runningPhase(projectRoot: dataRoot))
        }
    }

    /// Record the multi-state verdict (approved / approved_with_notes / needs_revision / pending).
    /// Port of `gates.set_state` / MCP `set_gate_state`.
    static func setState(
        projectDir: URL,
        phase: String,
        state: GateState,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?,
        editor: EditorViewModel? = nil,
        executionCoordinator: PipelinePhaseRunCoordinator,
        notes: String? = nil
    ) async throws {
        let approves = state == .approved || state == .approvedWithNotes
        if approves { try editor?.requireAppliedBriefEdits(phase: phase) }
        let lease = try beginGateMutation(
            projectDir: projectDir,
            label: "Update \(phase)",
            executionCoordinator: executionCoordinator
        )
        defer {
            executionCoordinator.endMutation(
                projectRoot: lease.root,
                id: lease.id
            )
        }
        let reviewed = try? PhaseArtifactReadState.contents(phase: phase, dataRoot: lease.root)
        if approves {
            try await requireApprovalReady(
                projectDir: projectDir,
                phase: phase,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract,
                editor: editor,
                executionCoordinator: executionCoordinator,
                mutationID: lease.id
            )
        }
        let resolved = try resolvedRegistryContext(
            projectDir: projectDir,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
        let order = try PhaseContractRuntime.order(workflow: resolved.workflow)
        if approves { try editor?.requireAppliedBriefEdits(phase: phase) }
        try mutate(
            projectDir: projectDir,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        ) { gates in
            let current = order.first {
                !gates.get($0).approved
            }
            guard gates.get(phase).approved || current == phase else {
                throw GateBlocked(
                    "Can't revise future phase \"\(phase)\" before reaching it."
                )
            }
            if approves { try requireUnchanged(since: reviewed, phase: phase, dataRoot: lease.root) }
            try GatesOperations.setStateAndInvalidateDownstream(
                &gates,
                phase: phase,
                state: state,
                order: order,
                notes: notes
            )
        }
    }

    /// Enforce the same deterministic gate rules the agent tool path does — fail-closed pack wiring,
    /// approve in order (all predecessors approved), and the active pack's per-phase artifact
    /// precondition (nil ⇒ approvable). `declaredPack` is the trusted session declaration.
    private static func approvalCheckContext(
        projectDir: URL,
        phase: String,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding?,
        declaredProductionContract: HostProductionContractBinding?
    ) throws -> NativeGateApprovalCheckContext {
        guard let root = DataRootResolver.dataRoot(of: projectDir) else {
            throw WriteError.notInitialized
        }
        let resolved = try resolvedRegistryContext(
            projectDir: projectDir,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
        return try approvalCheckContext(
            dataRoot: root,
            phase: phase,
            resolved: resolved
        )
    }

    private static func approvalCheckContext(
        dataRoot: URL,
        phase: String,
        resolved: NativeGateResolvedRegistry
    ) throws -> NativeGateApprovalCheckContext {
        let phaseAccess = try PipelinePhaseAccess.prepare(workflow: resolved.workflow)
        let requirement = try PhaseContractRuntime.gateRequirement(workflow: resolved.workflow, phase: phase, registry: resolved.registry)
        return NativeGateApprovalCheckContext(
            dataRoot: dataRoot,
            phase: phase,
            order: phaseAccess.order,
            phaseAccess: phaseAccess,
            requirement: requirement,
            workflow: resolved.workflow
        )
    }

    nonisolated private static func checkApproval(
        context: NativeGateApprovalCheckContext,
        gates: Gates,
        onStage: ((NativeGateApprovalStage) -> Void)? = nil
    ) throws {
        onStage?(.phaseAccess)
        try PipelinePhaseAccess.requireCurrentPhaseAndIntake(
            context.phase,
            dataRoot: context.dataRoot,
            prepared: context.phaseAccess
        )
        onStage?(.priorApprovals)
        try GateGuard.requirePriorApproved(
            gates,
            order: context.order,
            phase: context.phase
        )
        onStage?(.artifact)
        try PipelineGateEvidenceValidator.requireCurrent(
            phase: context.phase,
            dataRoot: context.dataRoot,
            requirement: context.requirement,
            workflow: context.workflow
        )
        if context.phase == "shotlist", context.workflow.packID == "musicvideo" {
            try PipelineMusicvideoProductionWriterV2.requireSungMouths(
                projection: ProductionPlanningLineageV2.projection(dataRoot: context.dataRoot), dataRoot: context.dataRoot)
        }
    }

    /// Reset `phase` and every following phase to unapproved. Port of `gates.rewind_to` /
    /// MCP `rewind`. The active pack contract supplies the exact downstream span.
    static func rewind(
        projectDir: URL,
        targetPhase: String,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?,
        executionCoordinator: PipelinePhaseRunCoordinator
    ) throws {
        let lease = try beginGateMutation(
            projectDir: projectDir,
            label: "Rewind \(targetPhase)",
            executionCoordinator: executionCoordinator
        )
        defer {
            executionCoordinator.endMutation(
                projectRoot: lease.root,
                id: lease.id
            )
        }
        let resolved = try resolvedRegistryContext(
            projectDir: projectDir,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
        let order = try PhaseContractRuntime.order(workflow: resolved.workflow)
        try mutate(
            projectDir: projectDir,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        ) { gates in
            _ = try GatesOperations.rewindTo(&gates, target: targetPhase, order: order)
        }
    }

    static func acceptFrameFindings(editor: EditorViewModel, expectedProject: URL?, audit: FrameAudit, snapshot: String, reason: String) async throws {
        guard let home = editor.workingRoot, home == expectedProject, let key = editor.openWorkingCopyKey else { throw WriteError.notInitialized }
        let lease = try beginGateMutation(projectDir: home, label: "Accept frame deviations", executionCoordinator: editor.pipelinePhaseRunCoordinator)
        var ownsLease = true
        defer { if ownsLease { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: lease.root, id: lease.id) } }
        let resolved = try resolvedRegistryContext(projectDir: home, declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        let order = try PhaseContractRuntime.order(workflow: resolved.workflow)
        try validateFrameFindings(audit, dataRoot: lease.root, order: order)
        try ProjectWorkingCopy.markDirty(key: key)
        let path = try FrameAuditAcceptanceStoreV1.location(audit: audit, dataRoot: lease.root)
        let paths = [path, PipelineLayout.url(PipelineLayout.gatesFile, in: lease.root),
                     PipelineLayout.url(PipelineLayout.lineageFile, in: lease.root)]
        try ArtifactTransaction.perform(paths: paths, dataRoot: lease.root) {
            try FrameAuditAcceptanceStoreV1.accept(audit: audit, expectedSnapshot: snapshot, reason: reason, dataRoot: lease.root)
            try PipelinePhaseMutationRecorder.record(phase: "frames", dataRoot: lease.root, captureLineage: true,
                declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        }
        editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: lease.root, id: lease.id)
        ownsLease = false
        editor.onPipelineChanged?()
        await editor.refreshEngineState()
    }

    private nonisolated static func validateFrameFindings(_ audit: FrameAudit, dataRoot: URL, order: [String]) throws {
        let gates = try YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile)
        guard order.first(where: { !gates.get($0).approved }) == "frames" else {
            throw WriteError.failed("Accept deviations only while Frames is the current phase. Explicitly rewind Frames to change an approved review.")
        }
        try GateGuard.requirePriorApproved(gates, order: order, phase: "frames")
        let manifest = try loadFramesManifest(dataRoot: dataRoot)
        guard let frame = manifest.shot(audit.shotId)?.frames.first(where: { $0.role == audit.role }),
              try ProjectLocalFile.resolve(frame.path, dataRoot: dataRoot) == ProjectLocalFile.resolve(audit.renderPath, dataRoot: dataRoot),
              Set(standardAuditCheckKeys).isSubset(of: Set(audit.checks.keys)) else {
            throw WriteError.failed("The findings do not belong to the current selected frame.")
        }
        try FrameAuditExpectations.requireCurrent(audit, dataRoot: dataRoot)
        if let style = try ProductionStyleStoreV1.load(dataRoot: dataRoot) {
            try FrameObservationStoreV1.requireStyleAudit(audit, style: style, dataRoot: dataRoot, requireAcceptedFindings: false)
        }
    }

    static func frameFindingsReadiness(editor: EditorViewModel, project: URL?, audit: FrameAudit, snapshot: String) async -> NativeGateApprovalReadiness {
        do {
            guard let home = project, editor.workingRoot == home,
                  let root = DataRootResolver.dataRoot(of: home) else { throw WriteError.notInitialized }
            try requireIdle(dataRoot: root, executionCoordinator: editor.pipelinePhaseRunCoordinator)
            let resolved = try resolvedRegistryContext(projectDir: home, declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
            let order = try PhaseContractRuntime.order(workflow: resolved.workflow)
            try await Task.detached(priority: .utility) {
                try validateFrameFindings(audit, dataRoot: root, order: order)
                guard try FrameAuditAcceptanceStoreV1.snapshot(audit: audit, dataRoot: root) == snapshot else {
                    throw WriteError.failed("The frame findings changed. Refresh the review.")
                }
            }.value
            guard editor.workingRoot == home else { throw WriteError.notInitialized }
            try requireIdle(dataRoot: root, executionCoordinator: editor.pipelinePhaseRunCoordinator)
            return .ready
        } catch { return .blocked(error.localizedDescription) }
    }

    private static func requireIdle(
        projectDir: URL,
        executionCoordinator: PipelinePhaseRunCoordinator
    ) throws {
        guard let root = DataRootResolver.dataRoot(of: projectDir) else {
            throw WriteError.notInitialized
        }
        try requireIdle(
            dataRoot: root,
            executionCoordinator: executionCoordinator
        )
    }

    private static func beginGateMutation(
        projectDir: URL,
        label: String,
        executionCoordinator: PipelinePhaseRunCoordinator
    ) throws -> (root: URL, id: UUID) {
        guard let root = DataRootResolver.dataRoot(of: projectDir) else {
            throw WriteError.notInitialized
        }
        guard let id = executionCoordinator.beginMutation(
            projectRoot: root,
            label: label
        ) else {
            let active = executionCoordinator.runningPhase(projectRoot: root)
                ?? "pipeline work"
            throw WriteError.failed(
                "Can't change pipeline gates while \(active) is running. "
                    + "Wait for it to finish."
            )
        }
        return (root, id)
    }

    private static func requireIdle(
        dataRoot: URL,
        executionCoordinator: PipelinePhaseRunCoordinator
    ) throws {
        guard let running = executionCoordinator.runningPhase(
            projectRoot: dataRoot
        )
        else { return }
        throw WriteError.failed(
            "Can't change pipeline gates while \(running) is running. Wait for the phase to finish."
        )
    }

    static func requireApprovalReady(
        projectDir: URL,
        phase: String,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?,
        editor: EditorViewModel? = nil,
        executionCoordinator: PipelinePhaseRunCoordinator,
        mutationID: UUID? = nil
    ) async throws {
        if let mutationID {
            try requireMutation(
                projectDir: projectDir,
                id: mutationID,
                executionCoordinator: executionCoordinator
            )
        } else {
            try requireIdle(
                projectDir: projectDir,
                executionCoordinator: executionCoordinator
            )
        }
        let context = try approvalCheckContext(
            projectDir: projectDir,
            phase: phase,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
        do {
            try await Task.detached(priority: .utility) {
                let gates = try YAMLArtifactStore(
                    dataRoot: context.dataRoot
                ).load(
                    Gates.self,
                    at: PipelineLayout.gatesFile
                )
                // Fresh per commit: each local file is hashed once here, and every hit re-checks its stat stamp.
                try FileDigest.$readinessCache.withValue(FileDigestReadinessCache.localVolumesOnly()) {
                    try checkApproval(context: context, gates: gates)
                }
            }.value
        } catch let blocked as GateBlocked {
            ProductionPlanningDiagnosticAcceptance.stage("approval-check." + phase + ".failed", error: blocked)
            throw WriteError.failed(blocked.message)
        } catch let error as WriteError {
            ProductionPlanningDiagnosticAcceptance.stage("approval-check." + phase + ".failed", error: error)
            throw error
        } catch {
            ProductionPlanningDiagnosticAcceptance.stage("approval-check." + phase + ".failed", error: error)
            throw WriteError.failed(error.localizedDescription)
        }
        try requireBriefResolution(dataRoot: context.dataRoot, phase: phase, editor: editor)
        try await requireLiveAssembly(projectDir: projectDir, phase: phase, editor: editor)
        if let mutationID {
            try requireMutation(
                dataRoot: context.dataRoot,
                id: mutationID,
                executionCoordinator: executionCoordinator
            )
        } else {
            try requireIdle(
                dataRoot: context.dataRoot,
                executionCoordinator: executionCoordinator
            )
        }
    }

    /// Planning is approved only while the project still has the resolution its Brief records.
    private static func requireBriefResolution(dataRoot: URL, phase: String, editor: EditorViewModel?) throws {
        guard let editor, phase != "render",
              editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) })?.standardizedFileURL == dataRoot.standardizedFileURL,
              let block = try BriefResolutionBinding.currentBlock(phase: phase, dataRoot: dataRoot, editor: editor) else { return }
        throw WriteError.failed(block)
    }

    private static func requireLiveAssembly(projectDir: URL, phase: String,
                                            editor: EditorViewModel?, pass: PipelineEvidenceReadPass? = nil) async throws {
        guard phase == "render" else { return }
        let home = projectDir.resolvingSymlinksInPath().standardizedFileURL
        guard let editor, editor.workingRoot?.resolvingSymlinksInPath().standardizedFileURL == home,
              let root = DataRootResolver.dataRoot(of: home) else {
            throw WriteError.failed("Open the assembled production before approving Render.")
        }
        let timeline = editor.timeline
        let media = try liveMediaURLs(editor)
        try await Task.detached(priority: .utility) {
            func check() throws {
                try PipelineProductionAssemblyWriter.requireCurrentTimeline(dataRoot: root, timeline: timeline, mediaURLs: media)
            }
            if let pass { try pass.reading(digests: readinessDigests, check) } else { try check() }
        }.value
        guard editor.workingRoot?.resolvingSymlinksInPath().standardizedFileURL == home, editor.timeline == timeline,
              try liveMediaURLs(editor) == media else {
            throw WriteError.failed("The cut changed during approval. Review the assembled production again.")
        }
    }

    private static func liveMediaURLs(_ editor: EditorViewModel) throws -> [String: URL] {
        var result: [String: URL] = [:]
        for asset in editor.mediaAssets {
            guard result.updateValue(asset.url, forKey: asset.id) == nil else {
                throw WriteError.failed("Two media files share an identity. Repair the media library before approving Render.")
            }
        }
        return result
    }

    private static func requireMutation(
        projectDir: URL,
        id: UUID,
        executionCoordinator: PipelinePhaseRunCoordinator
    ) throws {
        guard let root = DataRootResolver.dataRoot(of: projectDir) else {
            throw WriteError.notInitialized
        }
        try requireMutation(
            dataRoot: root,
            id: id,
            executionCoordinator: executionCoordinator
        )
    }

    private static func requireMutation(
        dataRoot: URL,
        id: UUID,
        executionCoordinator: PipelinePhaseRunCoordinator
    ) throws {
        guard executionCoordinator.holdsMutation(
            projectRoot: dataRoot,
            id: id
        ) else {
            throw WriteError.failed(
                "The pipeline gate mutation lost its execution reservation. Try again."
            )
        }
    }

    nonisolated private static func structuralApprovalReadiness(
        context: NativeGateApprovalCheckContext,
        gates: Gates,
        pass: PipelineEvidenceReadPass
    ) -> NativeGateApprovalReadiness {
        var stage = NativeGateApprovalStage.phaseAccess
        do {
            try pass.reading(digests: readinessDigests) {
                try checkApproval(context: context, gates: gates, onStage: { stage = $0 })
            }
            return try NativeGateApprovalReadiness(blocker: nil,
                note: context.phase == "storyboard" ? StoryboardUnusedEventsV1.approvalLine(dataRoot: context.dataRoot) : nil)
        } catch {
            var message = (error as? PhaseArtifactFailure).map {
                PipelineReadinessPresentation.message(for: $0.requirement, phase: context.phase)
            } ?? artifactMessage(context: context, stage: stage, error: error, pass: pass)
            if error is PipelineStoryboardSketchAssignments.Incomplete || error is PipelineMusicvideoProductionWriterV2.UnsungMouth {
                message = error.localizedDescription
            }
            if let missing = error as? BibleAnchorCoverageV1.Missing { message = PipelineReadinessPresentation.message(for: missing, phase: context.phase) }
            if case .phaseAccess = stage {
                let current = context.order.first { !gates.get($0).approved }
                if current != context.phase {
                    message = current.map { "Continue with \(PhaseDisplay.label($0)) before approving this phase." }
                        ?? "All phases are approved. Rewind explicitly before changing an approved artifact."
                } else if let manifest = context.phaseAccess.manifest,
                          let step = IntakePlanner.next(manifest.steps(for: context.phase), dataRoot: context.dataRoot,
                              ledger: IntakeLedger.load(dataRoot: context.dataRoot), workflowID: context.phaseAccess.contract?.manifest.contractID) {
                    message = "Complete the \(step.title) card before continuing."
                }
            }
            Log.project.debug("Pipeline approval blocked phase=\(context.phase): \(error.localizedDescription)")
            return .blocked(error.localizedDescription, userMessage: message)
        }
    }

    nonisolated private static func artifactMessage(context: NativeGateApprovalCheckContext, stage: NativeGateApprovalStage,
                                                    error: any Error, pass: PipelineEvidenceReadPass) -> String {
        guard case .artifact = stage else { return PipelineReadinessPresentation.message(for: stage, phase: context.phase) }
        if context.phase == "analysis", AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: context.dataRoot) == nil {
            return PipelineReadinessPresentation.analysisTrackMessage
        }
        let outdated = (try? pass.reading(digests: readinessDigests) {
            PipelineGateEvidenceValidator.inputsChanged(after: error, phase: context.phase, dataRoot: context.dataRoot, workflow: context.workflow)
        }) == true
        return outdated ? PipelineReadinessPresentation.outdatedMessage(phase: context.phase)
            : PipelineReadinessPresentation.message(for: stage, phase: context.phase)
    }

    private static func resolvedRegistryContext(
        projectDir: URL,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding?,
        declaredProductionContract: HostProductionContractBinding?
    ) throws -> NativeGateResolvedRegistry {
        let resolved: String?
        do {
            resolved = try ProjectPackGate.requireLiveMutation(
                projectURL: projectDir,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
        } catch {
            throw WriteError.failed(error.localizedDescription)
        }
        let registry = PackCatalog.registry(activePack: resolved)
        do {
            try GateGuard.requireWiredPack(
                declared: declaredPack,
                resolved: resolved,
                registry: registry
            )
        } catch let blocked as GateBlocked {
            throw WriteError.failed(blocked.message)
        }
        guard let dataRoot = DataRootResolver.dataRoot(of: projectDir) else { throw WriteError.notInitialized }
        guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract) else {
            throw WriteError.failed("This project has no production workflow.")
        }
        return NativeGateResolvedRegistry(registry: registry, workflow: workflow)
    }

    /// Load → mutate → save gates.yaml at the project's data root.
    private static func mutate(
        projectDir: URL,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding?,
        declaredProductionContract: HostProductionContractBinding?,
        _ body: (inout Gates) throws -> Void
    ) throws {
        guard let root = DataRootResolver.dataRoot(of: projectDir) else {
            throw WriteError.notInitialized
        }
        let store = YAMLArtifactStore(dataRoot: root)
        do {
            _ = try ProjectPackGate.requireLiveMutation(
                projectURL: projectDir,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
            var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
            let previous = gates
            try body(&gates)
            _ = try ProjectPackGate.requireLiveMutation(
                projectURL: projectDir,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
            try PipelineBibleLineageUpgrade.save(gates, replacing: previous, dataRoot: root, declaredPack: declaredPack,
                declaredBinding: declaredBinding, declaredProductionContract: declaredProductionContract) {
                try store.save(gates, to: PipelineLayout.gatesFile)
            }
        } catch let error as WriteError {
            throw error
        } catch let blocked as GateBlocked {
            throw WriteError.failed(blocked.message)
        } catch {
            throw WriteError.failed(error.localizedDescription)
        }
    }
}
