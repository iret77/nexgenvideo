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
                          approval: NativeGateApprovalReadiness = .ready,
                          noOpenPhase: Bool = false) -> PhaseApprovalSnapshot {
        PhaseApprovalSnapshot(phase: phase, root: root ?? self.root, revision: revision, refreshing: refreshing,
                              mutation: mutation, approval: approval, noOpenPhase: noOpenPhase)
    }

    private func verdict(_ snapshot: PhaseApprovalSnapshot, phase: String = "render", rewind: Bool = false,
                         revision: Int = 4) -> PhaseApprovalVerdict {
        snapshot.verdict(phase: phase, rewind: rewind, root: root, revision: revision)
    }

    @Test("A block names the decision the user still owes")
    func blockNamesTheOpenDecision() {
        let named = incomplete.naming(openDecision: "Does the mouse return?")
        #expect(named.userMessage == "Still to decide: Does the mouse return?")
        #expect(named.blocker == incomplete.blocker)
        #expect(incomplete.naming(openDecision: nil) == incomplete)
        #expect(NativeGateApprovalReadiness.ready.naming(openDecision: "Does the mouse return?") == .ready)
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

    @Test("A check without a phase judges a phase request only once it proved no phase is open")
    func phaselessCheckIsChecking() {
        #expect(verdict(snapshot(phase: nil)) == .checking)
        #expect(verdict(snapshot(phase: nil, approval: incomplete)) == .checking)
        #expect(verdict(snapshot(phase: nil), phase: "storyboard", rewind: true) == .ready)
        #expect(verdict(snapshot(phase: nil, mutation: .busy("render"))) == .blocked(busyRender))
        let noOpen = PhaseApprovalVerdict.blocked(PhaseApprovalSnapshot.noOpenPhaseMessage)
        #expect(verdict(snapshot(phase: nil, noOpenPhase: true)) == noOpen)
        #expect(verdict(snapshot(phase: nil, refreshing: true, noOpenPhase: true)) == .checking)
        #expect(verdict(snapshot(phase: nil, revision: 3, noOpenPhase: true)) == .checking)
        #expect(verdict(snapshot(phase: nil, noOpenPhase: true), phase: "storyboard", rewind: true) == .ready)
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

        let ownBlocker = GateApprovalControlState.resolve(reviewChecking: false, reviewReady: false, reviewBlocker: changed, shared: .checking)
        #expect(!ownBlocker.isChecking)
        #expect(ownBlocker.probeText == changed)
        #expect(!ownBlocker.isEnabled(isWorking: false, isBlocked: false))

        let ready = GateApprovalControlState.resolve(reviewChecking: false, reviewReady: true, reviewBlocker: nil, shared: .ready)
        #expect(ready.isEnabled(isWorking: false, isBlocked: false))
        #expect(ready.probeText == nil)
        #expect(!ready.isEnabled(isWorking: true, isBlocked: false))
        #expect(!ready.isEnabled(isWorking: false, isBlocked: true))
    }

    @Test("The decision card keeps its last checked phase only until the pipeline state loads")
    func decisionCardCheckPhase() throws {
        func state(_ json: String) throws -> ProjectStateData {
            try JSONDecoder().decode(ProjectStateData.self, from: Data(json.utf8))
        }
        let open = try state(#"{"phases":[{"phase":"storyboard","approved":true},{"phase":"render","approved":false}]}"#)
        let settled = try state(#"{"phases":[{"phase":"storyboard","approved":true},{"phase":"render","approved":true}]}"#)
        #expect(GateApprovalControlState.sharedCheckPhase(state: nil, lastChecked: "render") == "render")
        #expect(GateApprovalControlState.sharedCheckPhase(state: nil, lastChecked: nil) == nil)
        #expect(GateApprovalControlState.sharedCheckPhase(state: open, lastChecked: "storyboard") == "render")
        #expect(GateApprovalControlState.sharedCheckPhase(state: settled, lastChecked: "render") == nil)
    }

    @Test("A shared ready result stops counting once the engine state moves on")
    func sharedCheckFollowsEngineRevision() async throws {
        let home = try scaffold()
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

    @Test("Asking again for unchanged inputs keeps the verdict; a changed input or a retry checks again")
    func identicalRequestKeepsVerdict() async throws {
        let home = try scaffold()
        let editor = EditorViewModel()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        await editor.refreshEngineState()
        let phase = try #require(editor.projectState?.nextPhaseName)
        let dataRoot = try #require(editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        let model = editor.phaseApprovalReadiness
        func verdict() -> PhaseApprovalVerdict { model.verdict(phase: phase, rewind: false, editor: editor) }

        model.refresh(phase: phase, editor: editor)
        try await settle(model)
        try #require(verdict() == .ready)
        // Every panel and decision card asks after the same engine refresh; a late identical request must not withdraw approval.
        model.refresh(phase: phase, editor: editor)
        #expect(!model.isRefreshing)
        #expect(verdict() == .ready)

        let lease = try #require(editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: dataRoot, label: "Competing edit"))
        model.refresh(phase: phase, editor: editor)
        #expect(verdict() == .checking)
        try await settle(model)
        let busy = try #require(PhaseControlReadiness.busy("Competing edit").dockMessage)
        #expect(verdict() == .blocked(busy))
        editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: dataRoot, id: lease)
        model.refresh(phase: phase, editor: editor)
        #expect(verdict() == .checking)
        try await settle(model)
        #expect(verdict() == .ready)

        model.refresh(phase: phase, editor: editor, force: true)
        #expect(verdict() == .checking)
        try await settle(model)
        #expect(verdict() == .ready)
    }

    @Test("A reset discards the refresh it interrupts")
    func resetDiscardsPendingRefresh() async throws {
        let home = try scaffold()
        let editor = EditorViewModel()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        await editor.refreshEngineState()
        let phase = try #require(editor.projectState?.nextPhaseName)
        let model = editor.phaseApprovalReadiness

        model.refresh(phase: phase, editor: editor)
        model.reset()
        try await settle(model)
        #expect(model.phase == nil)
        #expect(model.root == nil)
        #expect(model.revision == nil)
        #expect(model.mutation == .checking)
        #expect(model.settled == nil)
        #expect(model.verdict(phase: phase, rewind: false, editor: editor) == .checking)

        model.refresh(phase: phase, editor: editor)
        try await settle(model)
        #expect(model.verdict(phase: phase, rewind: false, editor: editor) == .ready)
    }

    @Test("A finished check with no open phase names that reason instead of checking forever")
    func noOpenPhaseSettlesBlocked() async throws {
        let home = try scaffold()
        let editor = EditorViewModel()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        await editor.refreshEngineState()
        let phases = try #require(editor.projectState?.phases.map(\.phase))
        let requested = try #require(phases.last)
        let dataRoot = try #require(editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        for phase in phases { gates.set(phase, Gate(approved: true, state: .approved)) }
        try store.save(gates, to: PipelineLayout.gatesFile)
        await editor.refreshEngineState()
        try #require(editor.projectState != nil && editor.projectState?.nextPhaseName == nil)
        let model = editor.phaseApprovalReadiness

        model.refresh(phase: nil, editor: editor)
        model.reset()
        try await settle(model)
        #expect(!model.noOpenPhase)
        #expect(model.root == nil)
        #expect(model.verdict(phase: requested, rewind: false, editor: editor) == .checking)

        model.refresh(phase: requested, editor: editor)
        try await settle(model)
        try #require(model.phase == requested)
        // The decision card's refresh must drop the stale, already approved phase.
        model.refresh(phase: GateApprovalControlState.sharedCheckPhase(state: editor.projectState, lastChecked: model.phase),
                      editor: editor)
        #expect(model.phase == nil)
        #expect(model.verdict(phase: requested, rewind: false, editor: editor) == .checking)
        try await settle(model)
        #expect(model.verdict(phase: requested, rewind: false, editor: editor)
            == .blocked(PhaseApprovalSnapshot.noOpenPhaseMessage))
        #expect(model.verdict(phase: requested, rewind: true, editor: editor) == .ready)

        let control = GateApprovalControlState.resolve(reviewChecking: false, reviewReady: true, reviewBlocker: nil,
            shared: model.verdict(phase: requested, rewind: false, editor: editor))
        #expect(control.probeText == PhaseApprovalSnapshot.noOpenPhaseMessage)
        #expect(!control.isEnabled(isWorking: false, isBlocked: false))

        await editor.refreshEngineState()
        #expect(model.verdict(phase: requested, rewind: false, editor: editor) == .checking)
    }

    @Test("Treatment approval waits until the current version is the one on screen")
    func treatmentApprovalFollowsTheShownVersion() throws {
        let home = try scaffold()
        let editor = EditorViewModel()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        let dataRoot = try #require(editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        func write(_ version: Int) throws {
            let url = PipelineLayout.url(PipelineLayout.treatmentVersionFile(version), in: dataRoot)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("Version \(version)".utf8).write(to: url)
        }
        try write(1)
        #expect(editor.shownDocumentBlock(phase: "treatment") == nil)
        editor.storyPanelDrafts.shownTreatment = .init(version: nil)
        #expect(editor.shownDocumentBlock(phase: "treatment") != nil)
        editor.storyPanelDrafts.shownTreatment = .init(version: 1)
        #expect(editor.shownDocumentBlock(phase: "treatment") == nil)
        try write(2)
        #expect(editor.shownDocumentBlock(phase: "treatment") != nil)
        #expect(throws: GateBlocked.self) { try editor.requireShownDocument(phase: "treatment") }
        #expect(editor.shownDocumentBlock(phase: "script") == nil)
        editor.storyPanelDrafts.shownTreatment = .init(version: 2)
        #expect(editor.shownDocumentBlock(phase: "treatment") == nil)
    }

    @Test("Script approval waits until the current Script is the one on screen")
    func scriptApprovalFollowsTheShownScript() throws {
        let home = try scaffold()
        let editor = EditorViewModel()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        let dataRoot = try #require(editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        let url = dataRoot.appendingPathComponent(ScriptV1.currentPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let first = Data("Script 1".utf8), second = Data("Script 2".utf8)
        try first.write(to: url)
        #expect(editor.shownDocumentBlock(phase: "script") == nil, "No Script workspace is open")
        editor.storyPanelDrafts.shownScript = .init(sha256: nil)
        #expect(editor.shownDocumentBlock(phase: "script") != nil)
        editor.storyPanelDrafts.shownScript = .init(sha256: FileDigest.sha256(of: first))
        #expect(editor.shownDocumentBlock(phase: "script") == nil)
        let reviewed = try editor.reviewedContents(phase: "script")
        #expect(reviewed == [ScriptV1.currentPath: FileDigest.sha256(of: first)])
        try second.write(to: url)
        #expect(throws: GateBlocked.self) { try editor.requireShownDocument(phase: "script") }
        #expect(throws: GateBlocked.self) { try editor.reviewedContents(phase: "script") }
        #expect(editor.shownDocumentBlock(phase: "treatment") == nil)
        editor.storyPanelDrafts.shownScript = .init(sha256: FileDigest.sha256(of: second))
        #expect(editor.shownDocumentBlock(phase: "script") == nil)
        #expect(try editor.reviewedContents(phase: "script") != reviewed)
    }

    @Test("A starting check already knows whether the phase has a document")
    func startingCheckKnowsWhetherADocumentExists() async throws {
        let home = try scaffold()
        let editor = EditorViewModel()
        editor.projectURL = home
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        await editor.refreshEngineState()
        let model = editor.phaseApprovalReadiness

        model.refresh(phase: "render_review", editor: editor)
        #expect(model.mutation == .checking && model.documentMissing)
        #expect(model.expectsStart(of: "render_review") && !model.expectsStart(of: "project_init"))
        try await settle(model)
        #expect(!model.expectsStart(of: "render_review"), "After the check the phase's own status sets the height.")
        model.refresh(phase: "project_init", editor: editor)
        #expect(model.mutation == .checking && !model.documentMissing)
        #expect(!model.expectsStart(of: "project_init"))

        model.reset()
        try await settle(model)
    }

    private func scaffold() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("approval-readiness-\(UUID().uuidString).ngv")
        _ = try CurrentProductionProjectFixture.create(at: home, name: "Approval readiness")
        return home
    }

    private func settle(_ model: PhaseApprovalReadinessModel) async throws {
        let deadline = Date().addingTimeInterval(20)
        while model.isRefreshing, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!model.isRefreshing, "The shared approval check did not settle.")
    }
}
