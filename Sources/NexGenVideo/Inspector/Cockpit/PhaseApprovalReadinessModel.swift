import Foundation
import Observation

enum PhaseApprovalVerdict: Equatable {
    case checking
    case ready
    case blocked(String)
}

struct PhaseApprovalSnapshot: Equatable {
    static let unavailable = NativeGateApprovalReadiness.blocked("The pipeline state is unavailable.")
    static let unverifiedMessage = "The saved workflow could not be verified. Reopen the project, then request approval again."
    static let otherPhaseMessage = "This request is not for the current phase. Choose ‘Not yet’, then request a new approval."

    var phase: String?
    var root: URL?
    var revision: Int?
    var refreshing: Bool
    var mutation: PhaseControlReadiness
    var approval: NativeGateApprovalReadiness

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
        guard phase == requested else { return .blocked(Self.otherPhaseMessage) }
        return approval.isReady ? .ready : .blocked(approval.userMessage ?? PhaseDockReadiness.incompleteMessage)
    }
}

/// The one structural approval check shared by the phase dock, the workflow list and the gate decision card.
@MainActor @Observable
final class PhaseApprovalReadinessModel {
    private(set) var phase: String?
    private(set) var approval = PhaseApprovalSnapshot.unavailable
    private(set) var mutation = PhaseControlReadiness.checking
    private(set) var settled: PhaseDockReadiness?
    private(set) var revision: Int?
    private(set) var root: URL?
    private(set) var isRefreshing = false
    @ObservationIgnored private var token = 0
    @ObservationIgnored private var queued = false
    @ObservationIgnored private var task: Task<Void, Never>?

    var snapshot: PhaseApprovalSnapshot {
        PhaseApprovalSnapshot(phase: phase, root: root, revision: revision, refreshing: isRefreshing,
                              mutation: mutation, approval: approval)
    }

    func verdict(phase requested: String, rewind: Bool, editor: EditorViewModel) -> PhaseApprovalVerdict {
        snapshot.verdict(phase: requested, rewind: rewind, root: editor.workingRoot, revision: editor.engineStateRevision)
    }

    func reset() {
        token += 1
        phase = nil
        approval = PhaseApprovalSnapshot.unavailable
        mutation = .checking
        settled = nil
        revision = nil
        root = nil
    }

    func refresh(phase requested: String?, editor: EditorViewModel) {
        token += 1
        revision = nil
        phase = requested
        approval = .blocked("Checking approval readiness.")
        mutation = .checking
        queued = true
        guard task == nil else { return }
        isRefreshing = true
        task = Task { @MainActor in
            repeat {
                self.queued = false
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { break }
                let token = self.token
                let checkedPhase = self.phase
                let checkedRevision = editor.engineStateRevision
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
                self.approval = readiness.approval
                self.revision = checkedRevision
                self.root = dir
                if !self.mutation.isTransient {
                    self.settled = PhaseDockReadiness(phase: checkedPhase, mutation: self.mutation, approval: readiness.approval)
                }
            } while self.queued
            self.task = nil
            self.isRefreshing = false
        }
    }
}
