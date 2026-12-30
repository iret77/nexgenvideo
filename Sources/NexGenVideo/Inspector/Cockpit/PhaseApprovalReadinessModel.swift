import Foundation
import NexGenEngine
import Observation

enum PhaseApprovalVerdict: Equatable {
    case checking
    case ready
    case blocked(String)
}

struct PhaseApprovalSnapshot: Equatable {
    static let unavailable = NativeGateApprovalReadiness.blocked("The pipeline state is unavailable.")
    static let unverifiedMessage = "The saved workflow could not be verified. Reopen the project, then request approval again."
    static let otherPhaseMessage = "This request is not for the current phase. Choose ‘Later’, then request a new approval."
    static let noOpenPhaseMessage = "No phase is waiting for approval. Choose ‘Later’ to close this request."

    var phase: String?
    var root: URL?
    var revision: Int?
    var refreshing: Bool
    var mutation: PhaseControlReadiness
    var approval: NativeGateApprovalReadiness
    /// Set only by a finished check that found the loaded workflow has no next phase.
    var noOpenPhase = false

    func verdict(phase requested: String, rewind: Bool, root current: URL?, revision currentRevision: Int) -> PhaseApprovalVerdict {
        guard !refreshing, mutation != .checking, let root, let current,
              root.standardizedFileURL == current.standardizedFileURL, revision == currentRevision else { return .checking }
        switch mutation {
        case .checking: return .checking
        case .busy: return .blocked(mutation.dockMessage ?? Self.unverifiedMessage)
        case .failed: return .blocked(Self.unverifiedMessage)
        case .ready: break
        }
        if rewind { return .ready }
        guard let phase else { return noOpenPhase ? .blocked(Self.noOpenPhaseMessage) : .checking }
        guard phase == requested else { return .blocked(Self.otherPhaseMessage) }
        return approval.isReady ? .ready : .blocked(approval.userMessage ?? PhaseDockReadiness.incompleteMessage)
    }
}

/// The one structural approval check shared by the phase dock, the workflow list and the gate decision card.
@MainActor @Observable
final class PhaseApprovalReadinessModel {
    private(set) var phase: String?
    private(set) var artifact = PhaseArtifactReadState.unknown
    private(set) var approval = PhaseApprovalSnapshot.unavailable
    private(set) var mutation = PhaseControlReadiness.checking
    private(set) var settled: PhaseDockReadiness?
    private(set) var revision: Int?
    private(set) var root: URL?
    private(set) var isRefreshing = false
    private(set) var noOpenPhase = false
    /// Known when a check starts, so the dock can reserve the room of the Start question before the check ends.
    private(set) var documentMissing = false
    @ObservationIgnored private var token = 0
    @ObservationIgnored private var queued = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var request: Request?

    /// Every input of one check; the engine revision stamps the project files, the rest it does not.
    private struct Request: Equatable {
        struct Medium: Equatable {
            let id: String
            let url: URL
        }

        let phase: String?
        let root: URL
        let revision: Int
        let stateLoaded: Bool
        let declaredPack: String?
        let declaredBinding: ProjectPackBinding?
        let declaredContract: HostProductionContractBinding?
        let operation: String?
        let streaming: Bool
        let timeline: Timeline?
        let size: [Int]
        let media: [Medium]?

        @MainActor init?(phase: String?, editor: EditorViewModel, dataRoot: URL?) {
            guard let root = editor.workingRoot else { return nil }
            self.phase = phase
            self.root = root
            revision = editor.engineStateRevision
            stateLoaded = editor.projectState != nil
            declaredPack = editor.declaredPluginName
            declaredBinding = editor.declaredPluginBinding
            declaredContract = editor.declaredProductionContract
            operation = dataRoot
                .flatMap { editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: $0) }
            streaming = editor.agentService.isStreaming
            timeline = phase == "render" ? editor.timeline : nil
            size = [editor.timeline.width, editor.timeline.height]
            media = phase == "render" ? editor.mediaAssets.map { Medium(id: $0.id, url: $0.url) } : nil
        }
    }

    /// The phase's first check still runs and will end in the Start question.
    func expectsStart(of requested: String) -> Bool {
        phase == requested && documentMissing && settled?.phase != requested
    }

    var snapshot: PhaseApprovalSnapshot {
        PhaseApprovalSnapshot(phase: phase, root: root, revision: revision, refreshing: isRefreshing,
                              mutation: mutation, approval: approval, noOpenPhase: noOpenPhase)
    }

    func verdict(phase requested: String, rewind: Bool, editor: EditorViewModel) -> PhaseApprovalVerdict {
        Self.shownVerdict(snapshot.verdict(phase: requested, rewind: rewind, root: editor.workingRoot,
            revision: editor.engineStateRevision), phase: requested, rewind: rewind, editor: editor)
    }

    private static func shownVerdict(_ verdict: PhaseApprovalVerdict, phase: String, rewind: Bool,
                                     editor: EditorViewModel) -> PhaseApprovalVerdict {
        guard verdict == .ready, !rewind, let block = editor.shownTreatmentBlock(phase: phase) else { return verdict }
        return .blocked(block)
    }

    func reset() {
        token += 1
        queued = false
        request = nil
        phase = nil
        approval = PhaseApprovalSnapshot.unavailable
        artifact = .unknown
        mutation = .checking
        settled = nil
        revision = nil
        root = nil
        noOpenPhase = false
        documentMissing = false
    }

    /// One pass of the shared check owned by its caller, so a later background refresh cannot supersede it.
    func check(phase requested: String, rewind: Bool, editor: EditorViewModel) async -> PhaseApprovalVerdict {
        guard let dir = editor.workingRoot else { return .blocked(PhaseApprovalSnapshot.unverifiedMessage) }
        let checkedPhase = GateApprovalControlState.sharedCheckPhase(state: editor.projectState, lastChecked: phase)
        let checkedRevision = editor.engineStateRevision
        let checkedNoOpenPhase = checkedPhase == nil && editor.projectState != nil
            && editor.projectState?.nextPhaseName == nil
        let readiness = await NativeGateWriter.controlReadiness(
            projectDir: dir,
            phase: checkedPhase,
            declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract,
            editor: editor, executionCoordinator: editor.pipelinePhaseRunCoordinator
        )
        let snapshot = PhaseApprovalSnapshot(phase: checkedPhase, root: dir, revision: checkedRevision, refreshing: false,
            mutation: PhaseControlReadiness(readiness), approval: readiness.approval, noOpenPhase: checkedNoOpenPhase)
        return Self.shownVerdict(snapshot.verdict(phase: requested, rewind: rewind, root: editor.workingRoot,
            revision: editor.engineStateRevision), phase: requested, rewind: rewind, editor: editor)
    }

    /// Asking again for unchanged inputs keeps the pending or settled verdict; only an explicit retry forces a new check.
    /// A panel that already resolved the project's data root passes it, so the project file is not read again here.
    func refresh(phase requested: String?, editor: EditorViewModel, dataRoot resolved: URL? = nil, force: Bool = false) {
        let dataRoot = resolved ?? editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) }
        let request = Request(phase: requested, editor: editor, dataRoot: dataRoot)
        if !force, let request, request == self.request, isRefreshing || mutation == .ready { return }
        self.request = request
        token += 1
        revision = nil
        noOpenPhase = false
        phase = requested
        documentMissing = requested.flatMap { phase in
            dataRoot.map { PhaseArtifactReadState.isMissing(phase: phase, dataRoot: $0) }
        } ?? false
        approval = .blocked("Checking approval readiness.")
        mutation = .checking
        queued = true
        guard task == nil else { return }
        isRefreshing = true
        task = Task { @MainActor in
            repeat {
                try? await Task.sleep(for: .milliseconds(200))
                // A reset since the last refresh clears the request, so no pre-reset pass runs.
                guard !Task.isCancelled, self.queued else { break }
                self.queued = false
                let token = self.token
                let checkedPhase = self.phase
                let checkedRevision = editor.engineStateRevision
                // A phase-less request from a caller whose pipeline state has not loaded proves nothing.
                let checkedNoOpenPhase = checkedPhase == nil && editor.projectState != nil
                    && editor.projectState?.nextPhaseName == nil
                guard let dir = editor.workingRoot else { break }
                let readiness = await NativeGateWriter.controlReadiness(
                    projectDir: dir,
                    phase: checkedPhase,
                    declaredPack: editor.declaredPluginName,
                    declaredBinding: editor.declaredPluginBinding,
                    declaredProductionContract: editor.declaredProductionContract,
                    editor: editor, executionCoordinator: editor.pipelinePhaseRunCoordinator
                )
                guard token == self.token, self.phase == checkedPhase, editor.workingRoot == dir else { continue }
                self.mutation = PhaseControlReadiness(readiness)
                self.artifact = readiness.artifact
                self.approval = readiness.approval
                self.revision = checkedRevision
                self.root = dir
                self.noOpenPhase = checkedNoOpenPhase
                if !self.mutation.isTransient {
                    self.settled = PhaseDockReadiness(phase: checkedPhase, mutation: self.mutation, approval: readiness.approval, artifact: readiness.artifact)
                }
            } while self.queued
            self.task = nil
            self.isRefreshing = false
        }
    }
}
