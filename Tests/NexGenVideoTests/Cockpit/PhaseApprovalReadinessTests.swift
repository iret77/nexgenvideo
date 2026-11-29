import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Shared phase approval readiness")
struct PhaseApprovalReadinessTests {
    private let root = URL(fileURLWithPath: "/tmp/approval-readiness.ngv")
    private let incomplete = NativeGateApprovalReadiness.blocked("render/takes.yaml is missing.",
        userMessage: "Render is incomplete. Continue the phase before approval.")

    private var busyRender: String { PhaseControlReadiness.busy("render").dockMessage ?? "" }

    private func snapshot(phase: String? = "render", root: URL? = nil, revision: Int? = 4, refreshing: Bool = false,
                          mutation: PhaseControlReadiness = .ready,
                          approval: NativeGateApprovalReadiness = .ready) -> PhaseApprovalSnapshot {
        PhaseApprovalSnapshot(phase: phase, root: root ?? self.root, revision: revision, refreshing: refreshing,
                              mutation: mutation, approval: approval)
    }

    private func verdict(_ snapshot: PhaseApprovalSnapshot, phase: String = "render", rewind: Bool = false,
                         revision: Int = 4) -> PhaseApprovalVerdict {
        snapshot.verdict(phase: phase, rewind: rewind, root: root, revision: revision)
    }

    @Test("An unsettled shared check is never ready")
    func unsettledCheckIsChecking() {
        #expect(verdict(snapshot(refreshing: true)) == .checking)
        #expect(verdict(snapshot(mutation: .checking)) == .checking)
        #expect(verdict(snapshot(revision: nil)) == .checking)
        #expect(verdict(snapshot(revision: 3)) == .checking)
        #expect(verdict(snapshot(root: URL(fileURLWithPath: "/tmp/other.ngv"))) == .checking)
        #expect(snapshot().verdict(phase: "render", rewind: false, root: nil, revision: 4) == .checking)
    }

    @Test("A settled blocked check names its reason")
    func blockedCheckNamesReason() {
        #expect(verdict(snapshot(mutation: .busy("render"))) == .blocked(busyRender))
        #expect(verdict(snapshot(mutation: .failed("gates.yaml is unreadable."))) == .blocked(PhaseApprovalSnapshot.unverifiedMessage))
        #expect(verdict(snapshot(approval: incomplete)) == .blocked("Render is incomplete. Continue the phase before approval."))
        #expect(verdict(snapshot(approval: .blocked("agent-only detail"))) == .blocked(PhaseDockReadiness.incompleteMessage))
        #expect(verdict(snapshot(phase: "frames")) == .blocked(PhaseApprovalSnapshot.otherPhaseMessage))
    }

    @Test("Only a settled ready check for the current revision is ready")
    func settledReadyCheck() {
        #expect(verdict(snapshot()) == .ready)
        #expect(verdict(snapshot(phase: "render", approval: incomplete), phase: "storyboard", rewind: true) == .ready)
        #expect(verdict(snapshot(mutation: .busy("render")), phase: "storyboard", rewind: true) == .blocked(busyRender))
    }

    @Test("The decision card's approval waits for the shared check even when its own request check is ready")
    func decisionCardFollowsSharedCheck() {
        let checking = GateApprovalControlState.resolve(reviewChecking: false, reviewReady: true, reviewBlocker: nil, shared: .checking)
        #expect(checking.isChecking)
        #expect(!checking.isEnabled(isWorking: false, isBlocked: false))
        #expect(checking.probeText == GateApprovalControlState.checkingText)

        let blocked = GateApprovalControlState.resolve(reviewChecking: false, reviewReady: true, reviewBlocker: nil,
            shared: .blocked("Wait for Render Review to finish."))
        #expect(!blocked.isEnabled(isWorking: false, isBlocked: false))
        #expect(blocked.probeText == "Wait for Render Review to finish.")

        let changed = "This revision changed. Request a new approval for the updated artifact."
        let stale = GateApprovalControlState.resolve(reviewChecking: false, reviewReady: false, reviewBlocker: changed, shared: .ready)
        #expect(!stale.isEnabled(isWorking: false, isBlocked: false))
        #expect(stale.probeText == changed)

        let ownCheck = GateApprovalControlState.resolve(reviewChecking: true, reviewReady: false, reviewBlocker: nil, shared: .ready)
        #expect(ownCheck.probeText == GateApprovalControlState.checkingText)
        #expect(!ownCheck.isEnabled(isWorking: false, isBlocked: false))

        let ready = GateApprovalControlState.resolve(reviewChecking: false, reviewReady: true, reviewBlocker: nil, shared: .ready)
        #expect(ready.isEnabled(isWorking: false, isBlocked: false))
        #expect(ready.probeText == nil)
        #expect(!ready.isEnabled(isWorking: true, isBlocked: false))
        #expect(!ready.isEnabled(isWorking: false, isBlocked: true))
    }

    @Test("A shared ready result stops counting once the engine state moves on")
    func sharedCheckFollowsEngineRevision() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("approval-readiness-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: home)
        _ = try ProjectScaffold.initProject(home: home, name: "Approval readiness", mode: .beat)
        let editor = EditorViewModel()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        await editor.refreshEngineState()
        let phase = try #require(editor.projectState?.nextPhaseName)
        let model = editor.phaseApprovalReadiness

        model.refresh(phase: phase, editor: editor)
        #expect(model.verdict(phase: phase, rewind: false, editor: editor) == .checking)
        try await settle(model)
        #expect(model.verdict(phase: phase, rewind: false, editor: editor) == .ready)
        #expect(model.settled?.approves == true)

        let checkedRevision = editor.engineStateRevision
        await editor.refreshEngineState()
        try #require(editor.engineStateRevision != checkedRevision)
        #expect(model.verdict(phase: phase, rewind: false, editor: editor) == .checking)

        model.refresh(phase: phase, editor: editor)
        try await settle(model)
        #expect(model.verdict(phase: phase, rewind: false, editor: editor) == .ready)

        model.reset()
        #expect(model.verdict(phase: phase, rewind: false, editor: editor) == .checking)
        #expect(model.settled == nil)
    }

    private func settle(_ model: PhaseApprovalReadinessModel) async throws {
        let deadline = Date().addingTimeInterval(20)
        while model.isRefreshing, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!model.isRefreshing, "The shared approval check did not settle.")
    }
}
