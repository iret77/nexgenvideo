import AppKit
import NexGenEngine

@MainActor
enum ProductionV2PlanningAcceptance {
    static func run(context: ProductionPlanningAcceptanceFixture.Context, sourceVideo: URL,
                    driver: ProductionVisualSourcesDriver, generatedFirstShot: Bool, placesOnFirstShot: Bool = false,
                    sketchGeneration: ProductionV2GenerationAcceptance? = nil,
                    continuity: ([ShotPlanningDraftV1.ShotIntent]) -> [ContinuityRowV1] = ProductionPlanningAcceptanceFixture.emptyContinuity,
                    beforeShotPlanningApproval: (@MainActor (ProductionPlanningAcceptanceFixture.Context, ProductionVisualSourcesDriver) async throws -> Void)? = nil) async throws -> ShotPlanningDraftV1 {
        let visual = try await runStoryboard(context: context, sourceVideo: sourceVideo, driver: driver,
            generatesFirstShotSketches: sketchGeneration != nil)
        return try await runShotPlanning(context: context, visual: visual, sourceVideo: sourceVideo, driver: driver,
            generatedFirstShot: generatedFirstShot, placesOnFirstShot: placesOnFirstShot, continuity: continuity,
            beforeShotPlanningApproval: beforeShotPlanningApproval)
    }

    /// Shot Planning on the approved Storyboard: the draft as data, then native source choice, ranges, Undo and approval.
    static func runShotPlanning(context: ProductionPlanningAcceptanceFixture.Context, visual: StoryboardBundleSnapshot, sourceVideo: URL,
                                driver: ProductionVisualSourcesDriver, generatedFirstShot: Bool, placesOnFirstShot: Bool = false,
                                continuity: ([ShotPlanningDraftV1.ShotIntent]) -> [ContinuityRowV1],
                                beforeShotPlanningApproval: (@MainActor (ProductionPlanningAcceptanceFixture.Context, ProductionVisualSourcesDriver) async throws -> Void)? = nil) async throws -> ShotPlanningDraftV1 {
        let editor = context.editor, window = driver.window, root = context.dataRoot
        let draft = try await OwnerFlowData.writeShotPlanning(in: context, lookOnFirstShot: generatedFirstShot,
            placesOnFirstShot: placesOnFirstShot, continuity: continuity)
        try await driver.waitForPresentation(of: window, control: "pipeline.overview.select.shot_planning") {
            let readiness = editor.phaseApprovalReadiness
            let status = driver.text("pipeline.overview.select.shot_planning", in: window)
            return readiness.phase == "shot_planning" && readiness.revision == editor.engineStateRevision
                && !readiness.isRefreshing && (status == PipelinePhasePresentation.ready.label
                    || status == PipelinePhasePresentation.incomplete.label)
        }
        try await selectPhase("shot_planning", context: context, driver: driver)
        for (index, shot) in draft.shots.enumerated() where index != 0 || !generatedFirstShot {
            try await driver.picker("shot-planning.source-mode." + shot.shotID, title: "Imported footage",
                expected: SourceMode.imported.rawValue, in: window)
            try await driver.openShotPlanningSection(.references, control: "shot-planning.choose-source.", shotID: shot.shotID, in: window)
            let before = try await readDraft(context)
            try await driver.chooseFile(nil, in: window, trigger: "shot-planning.choose-source." + shot.shotID)
            guard try await readDraft(context) == before else { throw failed("Cancelling source selection changed Shot Planning.") }
            guard driver.state("shot-planning.source-mode." + shot.shotID, in: window) == true else {
                throw failed("Cancelling source selection locked the Shot Planning row.")
            }
            try await driver.chooseFile(sourceVideo, in: window, trigger: "shot-planning.choose-source." + shot.shotID)
            try await driver.wait("native source attached", seconds: 30) {
                driver.text("shot-planning.source-end." + shot.shotID, in: window) != nil
                    && !self.busy(editor)
            }
            let imported = try await readDraft(context)
            guard let selected = imported.shots.first(where: { $0.shotID == shot.shotID }),
                  selected.sourceMode == .imported, let source = selected.source,
                  let timing = visual.timing.shots.first(where: { $0.id == shot.shotID }) else {
                throw failed("The native source picker did not bind its selected video.")
            }
            let originalHash = try await Task.detached { try FileDigest.sha256(of: sourceVideo) }.value
            guard source.sha256 == originalHash else { throw failed("The native source picker bound different video bytes.") }
            let end = ProductionTimeEntry.seconds(timing.durationTicks, timebase: visual.timing.timebase)
            try await driver.fill("shot-planning.source-start." + shot.shotID, value: "0", in: window)
            try await driver.fill("shot-planning.source-end." + shot.shotID, value: end, in: window)
            try await applyShot(shot.shotID, context: context, driver: driver)
            let trimmed = try await readDraft(context)
            guard let range = trimmed.shots.first(where: { $0.shotID == shot.shotID })?.sourceInputRange,
                  range.startTicks == 0, range.timebase.representsSameTime(range.durationTicks,
                    as: timing.durationTicks, timebase: visual.timing.timebase) else {
                throw failed("The typed source range differs from the planned shot duration.")
            }
            try driver.record("native source range", fields: ["shotID": shot.shotID, "sha256": source.sha256,
                "startTicks": range.startTicks, "durationTicks": range.durationTicks])
        }
        try await editShotAndUndo(context: context, shotID: draft.shots[0].shotID, driver: driver)
        // The generated first shot may still wait for its sketch; the last planned shot always has one.
        guard let pictured = visual.timing.shots.last?.id, let home = editor.workingRoot else { throw failed("Shot Planning has no shot picture to open.") }
        try await ProductionShotPictureAcceptance.inspect(control: "shot-planning.picture." + pictured, shotID: pictured,
            board: visual, home: home, dataRoot: root, driver: driver, in: window)
        try await beforeShotPlanningApproval?(context, driver)
        let final = try await readDraft(context)
        try driver.capture("shot-planning-reviewed", target: window)
        try await approve("shot_planning", artifact: ShotPlanningDraftV1.currentPath, next: "bible", context: context, driver: driver)
        return final
    }

    static func selectPhase(_ phase: String, context: ProductionPlanningAcceptanceFixture.Context,
                            driver: ProductionVisualSourcesDriver) async throws {
        try await clickOverviewRow(phase, in: driver.window, editor: context.editor, driver: driver)
        try await driver.wait("selected phase " + phase) { context.editor.productionSelectedPhase == phase }
    }

    // The Workflow overview loads when it first appears; its rows exist only once that load ends.
    static func clickOverviewRow(_ phase: String, in window: NSWindow, editor: EditorViewModel,
                                 driver: ProductionVisualSourcesDriver) async throws {
        let id = "pipeline.overview.select." + phase
        try await driver.wait("Workflow overview lists " + phase, seconds: 30) { driver.text(id, in: window) != nil }
        // A phase change re-lays out the overview rows; approach only a row whose status and frame held still
        // after the shared readiness check of the current engine revision has finished.
        func readinessSettled() -> Bool {
            let readiness = editor.phaseApprovalReadiness
            return !readiness.isRefreshing && readiness.revision == editor.engineStateRevision
        }
        func settledStatus() async throws -> String? {
            var shownStatus = driver.text(id, in: window)
            try await driver.waitForPresentation(of: window, control: id) {
                let status = driver.text(id, in: window)
                defer { shownStatus = status }
                return readinessSettled() && status != nil && status == shownStatus
            }
            return shownStatus
        }
        var settled = try await settledStatus()
        // A readiness check or revision that starts between the settle and Down refuses the click before any Down;
        // the row is then settled again and approached anew.
        try await driver.click(id, in: window, enabled: false,
                               preDown: { readinessSettled() && driver.text(id, in: window) == settled },
                               resettle: { settled = try await settledStatus() })
    }

    /// The document each native approval from Script to Render names, in approval order.
    nonisolated static func approvedDocuments(revision: Int) -> [(phase: String, path: String)] {
        [("script", ScriptV1.currentPath), ("storyboard", StoryboardV2.currentPath), ("shot_planning", ShotPlanningDraftV1.currentPath),
         ("bible", PipelineLayout.bibleFile), ("shotlist", ProductionPlanProjectionV1.versionPath(revision)),
         ("sanity", PipelineLayout.sanityReportFile), ("frames", PipelineLayout.framesManifestFile),
         ("render_review", RenderReviewV1.currentPath), ("render", PipelineLayout.renderManifestFile(phase: "final"))]
    }

    static func approve(_ phase: String, artifact: String, next: String?, context: ProductionPlanningAcceptanceFixture.Context,
                        driver: ProductionVisualSourcesDriver, beforeCoreHandoff: (@MainActor () async throws -> Void)? = nil) async throws {
        if context.editor.declaredPluginBinding?.id == "musicvideo" {
            guard beforeCoreHandoff == nil else { throw failed("The Music Video approval has no Core handoff to act before.") }
            let evidence = try await MusicvideoNativeAcceptance.approve(phase, editor: context.editor, evidenceURL: driver.output)
            guard evidence.nextPhase == (next ?? "complete") else { throw failed("The native gate advanced to the wrong V2 phase.") }
            guard let row = try ProductionPlanningAcceptanceFixture.object(evidence) as? [String: Any] else {
                throw failed("Native gate evidence is not an object.")
            }
            try driver.record("native approval " + phase, fields: row)
            return
        }
        let root = context.dataRoot
        try await driver.wait("native gate runtime idle") { !context.editor.agentService.isStreaming }
        let priorMessages = Set(context.editor.agentService.messages.map(\.id))
        let before = try await Task.detached { try FileDigest.sha256(of: root.appendingPathComponent(PipelineLayout.gatesFile)) }.value
        let approval = try await requestApproval(phase, artifact: artifact, context: context)
        if context.editor.shownProductionPhase != phase {
            try await driver.wait("show the requested " + phase) {
                driver.state("agent.gate.show-phase", in: driver.window) == true
                    && WorkspaceUIAcceptance.probeFrame(identifier: "agent.gate.approve", in: driver.window) == nil
            }
            try await driver.click("agent.gate.show-phase", in: driver.window)
        }
        // The gate is held by any operation on its project; a review surface that has not loaded this revision is about to start one.
        func approvalReady() -> Bool {
            context.editor.agentService.pendingGateApproval?.id == approval.id && context.editor.shownProductionPhase == phase
                && driver.text("agent.gate.decline", in: driver.window) == "Later"
                && driver.state("agent.gate.approve", in: driver.window) == true
                && driver.state("agent.gate.changes", in: driver.window) == true
                && WorkspaceUIAcceptance.probeFrame(identifier: "agent.gate.show-phase", in: driver.window) == nil
                && !AgentSurfaceState.Input.current(editor: context.editor).gateApprovalBlocked
                && !busy(context.editor) && reviewSurfaceSettled(context.editor, in: driver.window)
        }
        try await driver.wait("ready native approval " + phase) { approvalReady() }
        try await driver.reveal("agent.gate.approve", in: driver.window)
        // Every sample of the stability window must see the gate ready; the Down is refused if it changed since.
        try await driver.waitForPresentation(of: driver.window, control: "agent.gate.approve", ready: approvalReady)
        try driver.visible(["agent.gate.decline", "agent.gate.approve"], in: driver.window)
        try driver.capture("approve-" + phase, target: driver.window)
        try await driver.click("agent.gate.approve", in: driver.window, preDown: approvalReady)
        let clicked = ProcessInfo.processInfo.systemUptime, clickedRevision = context.editor.engineStateRevision
        func approvalProgress() -> [String: Any] {
            let editor = context.editor
            return ["elapsed": ProcessInfo.processInfo.systemUptime - clicked, "revisionAtClick": clickedRevision,
                    "revision": editor.engineStateRevision, "streaming": editor.agentService.isStreaming,
                    "decisionPending": editor.agentService.pendingGateApproval != nil, "phaseBusy": busy(editor),
                    "approved": editor.projectState?.phases.first(where: { $0.phase == phase })?.approved == true,
                    "nextPhase": editor.projectState?.nextPhaseName ?? "none",
                    "handedOver": editor.agentService.messages.contains { !priorMessages.contains($0.id) && $0.role == .user }]
        }
        do {
            try await driver.wait("approved " + phase) {
                context.editor.agentService.pendingGateApproval == nil
                    && context.editor.projectState?.phases.first(where: { $0.phase == phase })?.approved == true
                    && (next == nil || context.editor.projectState?.nextPhaseName == next)
            }
        } catch {
            try? driver.observe("approval " + phase + " at timeout", fields: approvalProgress())
            throw error
        }
        try driver.observe("approval " + phase + " settled", fields: approvalProgress())
        try await beforeCoreHandoff?()
        try await driver.wait("Core native approval handoff " + phase, seconds: 30) {
            !context.editor.agentService.isStreaming && context.editor.agentService.messages.contains {
                !priorMessages.contains($0.id) && $0.role == .assistant && $0.blocks.contains {
                    if case .text(let value) = $0 { return value == "Acceptance transport received " + (next ?? "complete") + "." }
                    return false
                }
            }
        }
        let handoffHidden = context.editor.agentService.messages.last(where: { $0.role == .user && !priorMessages.contains($0.id) })
            .map({ $0.hidden && $0.userPresentation == nil }) == true
        guard handoffHidden else { throw failed("The Core phase handoff was shown as an authored user turn.") }
        let gate = try await Task.detached { try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile).get(phase) }.value
        let records = context.editor.agentService.messages.filter { !priorMessages.contains($0.id) }
            .flatMap(\.hostStateRecords).filter { $0.state == .approved }
        guard gate.approved, gate.state == .approved, gate.approvedBy == "user", gate.notes == approval.notes,
              let fingerprint = approval.artifactFingerprint, fingerprint.matches(dataRoot: root),
              records.count == 1, records[0].phase == phase, records[0].currentSHA256 == fingerprint.sha256 else {
            throw failed("The native approval did not persist the reviewed phase, bytes and lineage.")
        }
        let after = try await Task.detached { try FileDigest.sha256(of: root.appendingPathComponent(PipelineLayout.gatesFile)) }.value
        guard before != after else { throw failed("Native approval left the persisted gates unchanged.") }
        try driver.record("native approval " + phase, fields: ["phase": phase, "nextPhase": next ?? "complete",
            "approvedPersisted": gate.approved, "approvalState": gate.state.rawValue,
            "artifactSHA256": fingerprint.sha256, "lineageSHA256": fingerprint.lineageSHA256 as Any? ?? NSNull(),
            "handoffHidden": handoffHidden, "gatesBeforeSHA256": before, "gatesAfterSHA256": after])
    }

    static func runStoryboard(context: ProductionPlanningAcceptanceFixture.Context, sourceVideo: URL,
                              driver: ProductionVisualSourcesDriver,
                              generatesFirstShotSketches: Bool = false,
                              variant: OwnerFlowData.Variant = .musicvideo) async throws -> StoryboardBundleSnapshot {
        let editor = context.editor, window = driver.window, root = context.dataRoot
        try await selectPhase("script", context: context, driver: driver)
        let scriptBefore = try await Task.detached { try PlanningWriterIO.script(dataRoot: root) }.value
        guard let scene = scriptBefore.scenes.first else { throw failed("Script has no scene.") }
        try await driver.click("script.scene.edit." + scene.id, in: window)
        let sheet = try await driver.sheet("script.scene.title")
        let title = scene.title + " — native revision"
        try await driver.fill("script.scene.title", value: title, in: sheet)
        try driver.visible(["script.scene.cancel", "script.scene.apply"], in: sheet)
        try driver.capture("script-edit", target: sheet)
        try await driver.click("script.scene.apply", in: sheet)
        try await driver.wait("Script edit committed") { window.attachedSheet == nil }
        let scriptAfter = try await Task.detached { try PlanningWriterIO.script(dataRoot: root) }.value
        guard scriptAfter.header.revision > scriptBefore.header.revision,
              scriptAfter.scenes.first?.title == title, scriptAfter.events == scriptBefore.events else {
            throw failed("Native Script edit did not preserve its events and publish the typed title.")
        }
        try driver.record("native Script revision", fields: ["before": scriptBefore.header.revision,
            "after": scriptAfter.header.revision, "title": title])
        try await approve("script", artifact: ScriptV1.currentPath, next: "storyboard", context: context, driver: driver)

        let initial = try await OwnerFlowData.writeStoryboard(in: context, variant: variant)
        try await selectPhase("storyboard", context: context, driver: driver)
        guard let first = initial.timing.shots.first, let firstMoment = first.moments.first else {
            throw failed("Storyboard has no usable shot.")
        }
        let second = try OwnerFlowData.secondMoment(initial)
        let offset = second.offsetTicks
        let seconds = ProductionTimeEntry.seconds(offset, timebase: initial.timing.timebase)
        try await driver.contextMenu("storyboard.moment." + firstMoment.id, path: ["Add sketch moment…"], in: window)
        let momentSheet = try await driver.sheet("storyboard.edit.first")
        try await driver.fill("storyboard.edit.first", value: seconds, in: momentSheet)
        let intent = second.intent
        try await driver.fill("storyboard.edit.second", value: intent, in: momentSheet)
        try driver.visible(["storyboard.edit.cancel", "storyboard.edit.apply"], in: momentSheet)
        try driver.capture("add-moment", target: momentSheet)
        try await driver.click("storyboard.edit.apply", in: momentSheet)
        try await driver.wait("second moment committed") { window.attachedSheet == nil }
        let added = try await board(context, requireVisuals: false)
        guard added.timing.shots.map(\.id) == initial.timing.shots.map(\.id),
              added.timing.shots.map(\.startTicks) == initial.timing.shots.map(\.startTicks),
              added.timing.shots.map(\.durationTicks) == initial.timing.shots.map(\.durationTicks),
              let changed = added.timing.shots.first, changed.moments.count == first.moments.count + 1,
              changed.moments.contains(where: { $0.offsetTicks == offset && $0.intent == intent }) else {
            throw failed("Adding a sketch moment changed shot identity/timing or failed to preserve the typed moment.")
        }
        func clickHistoryButton(_ id: String, fingerprint: String) async throws -> Int {
            func ready() -> Bool {
                window.isKeyWindow && window.attachedSheet == nil && !busy(editor)
                    && driver.text("storyboard.v2.workspace", in: window) == fingerprint
                    && driver.state(id, in: window) == true
            }
            try await driver.waitForPresentation(of: window, control: id, ready: ready)
            let revision = editor.engineStateRevision
            try await driver.click(id, in: window, preDown: ready)
            return revision
        }
        let beforeUndo = try await clickHistoryButton("storyboard.undo", fingerprint: added.fingerprint)
        try await driver.wait("Storyboard Undo committed", seconds: 30) { editor.engineStateRevision > beforeUndo && !busy(editor) }
        let undone = try await board(context, requireVisuals: false)
        guard sameBoardContents(undone, initial), undone.storyboard.header.revision > added.storyboard.header.revision else {
            throw failed("Native Storyboard Undo did not restore the preceding moments and timing.")
        }
        let beforeRedo = try await clickHistoryButton("storyboard.redo", fingerprint: undone.fingerprint)
        try await driver.wait("Storyboard Redo committed", seconds: 30) { editor.engineStateRevision > beforeRedo && !busy(editor) }
        let restored = try await board(context, requireVisuals: false)
        guard sameBoardContents(restored, added), restored.storyboard.header.revision > undone.storyboard.header.revision else {
            throw failed("Native Storyboard Redo did not restore the additional moment.")
        }
        try OwnerFlowData.requireMomentRows(dataRoot: root, variant: variant)
        try driver.record("multiple moments with native Undo and Redo", fields: ["shotID": first.id,
            "momentIDs": restored.timing.shots.first!.moments.map(\.id), "offsetTicks": offset,
            "shotCount": restored.timing.shots.count, "durationTicks": first.durationTicks,
            "addedRevision": added.storyboard.header.revision, "undoneRevision": undone.storyboard.header.revision,
            "redoneRevision": restored.storyboard.header.revision])
        guard let moment = restored.timing.shots.first?.moments.first else { throw failed("No sketch moment to review.") }
        try await deferStoryboardReview(momentID: moment.id, context: context, driver: driver)
        try await assignSketches(context: context, sourceVideo: sourceVideo, driver: driver,
            skippingFirstShot: generatesFirstShotSketches)
        let visual = try await board(context)
        if !generatesFirstShotSketches { try await playMoments(visual, editor: editor, driver: driver) }
        try await approve("storyboard", artifact: StoryboardV2.currentPath, next: "shot_planning", context: context, driver: driver)

        return visual
    }

    /// The sketch pass after References: generated sketches appear on the approved Board and in its Animatic.
    static func sketchPass(context: ProductionPlanningAcceptanceFixture.Context, generation: ProductionV2GenerationAcceptance,
                           driver: ProductionVisualSourcesDriver) async throws {
        try await selectPhase("storyboard", context: context, driver: driver)
        try await ProductionStoryboardGenerationAcceptance.run(context: context, generation: generation, driver: driver)
        let root = context.dataRoot
        let sketched = try await Task.detached { try PlanningWriterIO.sketchedStoryboard(dataRoot: root) }.value
        try await playMoments(sketched, editor: context.editor, driver: driver)
        try await selectPhase("shotlist", context: context, driver: driver)
    }

    private static let storyboardNote = "Keep the timing and identify the missing storyboard sketches."
    private static let storyboardReply = "Acceptance transport received storyboard with the deferred approval and sketch direction."

    static func recordingReply(_ request: AgentRuntimeTurnRequest, phase: String) -> String {
        let input: [String] = request.currentMessage.content.compactMap { if case .text(let value) = $0 { value } else { nil } }
        if phase == "storyboard", input.contains(where: { $0.contains("The user chose Later for Approve Storyboard") }),
           input.contains(where: { $0.contains("\n" + storyboardNote + "\n") }) {
            return storyboardReply
        }
        return "Acceptance transport received " + phase + "."
    }

    private static func deferStoryboardReview(momentID: String, context: ProductionPlanningAcceptanceFixture.Context,
                                               driver: ProductionVisualSourcesDriver) async throws {
        let service = context.editor.agentService, window = driver.window, root = context.dataRoot
        let sketch = "storyboard.sketch.sources." + momentID
        let gateURL = root.appendingPathComponent(PipelineLayout.gatesFile)
        let before = try Data(contentsOf: gateURL)
        let approval = try await requestApproval("storyboard", artifact: StoryboardV2.currentPath, context: context)
        try await driver.wait("a Storyboard without sketches can be approved") {
            driver.state("agent.gate.approve", in: window) == true
                && driver.state(sketch, in: window) == false
                && driver.text("agent.gate.decline", in: window) == "Later"
                && driver.state("agent.gate.decline", in: window) == true
        }
        try await driver.reveal("agent.gate.decline", in: window)
        try driver.visible(["agent.gate.decline", "agent.gate.approve"], in: window)
        try driver.capture("storyboard-approvable-without-sketches", target: window)
        guard let fingerprint = approval.artifactFingerprint, let lineage = fingerprint.lineageSHA256,
              service.pendingGateApproval?.id == approval.id, fingerprint.matches(dataRoot: root),
              !service.isStreaming, !service.hasPendingHostFollowUp else { throw failed("Missing the idle, bound Storyboard decision.") }
        let prior = Set(service.messages.map(\.id))
        try await driver.click("agent.gate.decline", in: window)
        try await driver.wait("Later leaves Storyboard editable") {
            service.pendingGateApproval == nil && driver.state(sketch, in: window) == true
                && driver.state("production.changes", in: window) == true
        }
        let deferred = service.messages.filter { !prior.contains($0.id) }
        let records = deferred.flatMap(\.hostStateRecords)
        let after = try Data(contentsOf: gateURL)
        let stored = try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile)
        guard deferred.count == 1, deferred[0].role == .assistant, deferred[0].blocks.isEmpty,
              records.count == 1, records[0].state == .declined, records[0].phase == "storyboard",
              records[0].note == nil, records[0].currentSHA256 == fingerprint.sha256,
              service.approvalWasPostponed(phase: "storyboard", dataRoot: root),
              !service.hasPendingHostFollowUp, !service.isStreaming, service.streamError == nil,
              before == after, context.editor.projectState?.nextPhaseName == "storyboard",
              !stored.get("storyboard").approved else {
            throw failed("Later changed the gate, lost the decision or started another turn.")
        }
        try driver.record("Storyboard approval postponed", fields: [
            "decision": records[0].state.rawValue, "phase": records[0].phase, "requestID": approval.id,
            "artifactSHA256": fingerprint.sha256, "lineageSHA256": lineage,
            "sketchEditable": driver.state(sketch, in: window) == true,
            "gatesBeforeSHA256": FileDigest.sha256(of: before), "gatesAfterSHA256": FileDigest.sha256(of: after),
            "userTurns": deferred.filter { $0.role == .user }.count, "pendingFollowUp": service.hasPendingHostFollowUp])
        try await driver.click("production.changes", in: window)
        try await driver.fill("production.note.field", value: storyboardNote, in: window)
        let priorDirection = Set(service.messages.map(\.id))
        guard priorDirection == prior.union([deferred[0].id]), !service.hasPendingHostFollowUp, !service.isStreaming else {
            throw failed("A turn started before the user submitted direction.")
        }
        try await driver.click("production.note.send", in: window)
        try await driver.wait("explicit sketch direction reaches the Storyboard runtime once") {
            !service.isStreaming && service.messages.contains { message in
                !priorDirection.contains(message.id) && message.role == .assistant && message.blocks.contains {
                    if case .text(let text) = $0 { return text == storyboardReply }
                    return false
                }
            }
        }
        let orders = service.messages.filter { !priorDirection.contains($0.id) && $0.role == .user }
        guard orders.count == 1, orders[0].hidden, orders[0].userPresentation?.typedText == storyboardNote,
              orders[0].contextHint?.contains("The user chose Later for " + approval.decisionTitle) == true,
              !service.approvalWasPostponed(phase: "storyboard", dataRoot: root),
              service.pendingGateApproval == nil, !service.hasPendingHostFollowUp, service.streamError == nil,
              fingerprint.matches(dataRoot: root), try Data(contentsOf: gateURL) == before else {
            throw failed("The explicit Storyboard direction lost its note, repeated a turn or changed the gate.")
        }
        try driver.record("Storyboard direction after Later", fields: [
            "requestID": approval.id, "note": orders[0].userPresentation?.typedText ?? "",
            "userTurns": orders.count, "deferredContextReceived": true, "hidden": orders[0].hidden])
    }

    private static func requestApproval(_ phase: String, artifact: String, context: ProductionPlanningAcceptanceFixture.Context) async throws -> GateApproval {
        let root = context.dataRoot
        guard let sessionID = context.editor.agentService.currentSessionId else {
            throw failed("The native gate request has no actual recording-runtime session.")
        }
        let fingerprint = try await Task.detached { GateArtifactFingerprint(path: artifact,
            sha256: try FileDigest.sha256(of: root.appendingPathComponent(artifact)),
            lineageSHA256: try? FileDigest.sha256(of: root.appendingPathComponent(PipelineLayout.lineageFile)), phase: phase) }.value
        // Project setup has no inputs, so a new project records its first lineage after this gate.
        guard phase == "project_init" || fingerprint.lineageSHA256 != nil else { throw failed("The \(phase) request has no recorded lineage.") }
        let request = try context.editor.agentService.requestGateApproval(.init(phase: phase, dataRoot: root,
            declaredPack: context.editor.declaredPluginName, declaredBinding: context.editor.declaredPluginBinding,
            declaredProductionContract: context.editor.declaredProductionContract,
            sessionId: sessionID, artifactFingerprint: fingerprint), origin: .inAppChat(sessionID: sessionID))
        guard request.isNew, request.matchesRequestedApproval else { throw failed("Unexpected existing gate request.") }
        return request.approval
    }

    private static func assignSketches(context: ProductionPlanningAcceptanceFixture.Context, sourceVideo: URL,
                                      driver: ProductionVisualSourcesDriver, skippingFirstShot: Bool) async throws {
        let current = try await board(context, requireVisuals: false)
        let sourceHash = try await Task.detached { try FileDigest.sha256(of: sourceVideo) }.value
        var expectedFingerprint = current.fingerprint
        for shot in current.timing.shots.dropFirst(skippingFirstShot ? 1 : 0) {
            for moment in shot.moments {
                let id = "storyboard.sketch.sources." + moment.id
                let window = driver.window
                let fingerprint = expectedFingerprint
                func ready() -> Bool {
                    window.isKeyWindow && window.attachedSheet == nil && !busy(context.editor)
                        && driver.text("storyboard.v2.workspace", in: window) == fingerprint && driver.state(id, in: window) == true
                }
                try await driver.revealStoryboardMoment(id, momentID: moment.id, tiles: ProductionVisualSourcesDriver.storyboardTiles(current.timing.shots),
                                                        fingerprint: fingerprint)
                try await driver.waitForPresentation(of: window, control: id, ready: ready)
                try await driver.contextMenu(id, path: ["Capture source video frame…"], in: window, preDown: ready)
                let sheet = try await driver.sheet("storyboard.native-sketch.choose", waitForControl: true)
                guard driver.state("storyboard.native-sketch.confirm", in: sheet) == false else { throw failed("An unprepared sketch is assignable.") }
                try await driver.chooseFile(sourceVideo, in: sheet)
                try await driver.wait("selected source video and time entry") {
                    window.attachedSheet === sheet && sheet.isKeyWindow
                        && driver.text("storyboard.native-sketch.source-video", in: sheet) == sourceHash
                        && driver.state("storyboard.native-sketch.source-seconds", in: sheet) == true
                }
                let time = ProductionTimeEntry.seconds(moment.offsetTicks, timebase: current.timing.timebase)
                try await driver.fill("storyboard.native-sketch.source-seconds", value: time, in: sheet)
                try await driver.click("storyboard.native-sketch.preview-frame", in: sheet)
                try await driver.wait("actual decoded sketch preview", seconds: 30) {
                    driver.state("storyboard.native-sketch.confirm", in: sheet) == true
                        && driver.text("storyboard.native-sketch.image", in: sheet)?.count == 64
                }
                let imageHash = driver.text("storyboard.native-sketch.image", in: sheet)
                try await driver.reveal("storyboard.native-sketch.image", in: sheet)
                try driver.visible(["storyboard.native-sketch.image", "storyboard.native-sketch.cancel", "storyboard.native-sketch.confirm"], in: sheet)
                try driver.capture("sketch-preview-" + moment.id, target: sheet)
                try await driver.click("storyboard.native-sketch.confirm", in: sheet)
                try await driver.wait("native sketch assignment") { driver.window.attachedSheet == nil }
                let saved = try await board(context, requireVisuals: false)
                guard let assigned = saved.timing.shots.first(where: { $0.id == shot.id })?.moments.first(where: { $0.id == moment.id })?.asset else {
                    throw failed("The native sketch assignment has no canonical asset proof.")
                }
                let root = context.dataRoot
                let proof = try await Task.detached {
                    _ = try ProjectLocalFile.requireHash(assigned.proof.sha256, at: assigned.proof.path, dataRoot: root)
                    let proof = try PlanningWriterIO.read(StoryboardSketchProofV1.self, at: assigned.proof.path, dataRoot: root)
                    try PipelineStoryboardNativeMedia.requireCurrent(proof, dataRoot: root)
                    return proof
                }.value
                guard assigned.image.sha256 == imageHash, proof.image == assigned.image,
                      case .sourceFrame(let video, let clock, let ticks, _, _) = proof.source,
                      video.sha256 == sourceHash, clock.ticksPerSecond > 0, clock.ticksPerSecond <= Int64(Int32.max),
                      current.timing.timebase.ticksPerSecond > 0, current.timing.timebase.ticksPerSecond <= Int64(Int32.max),
                      ticks / clock.ticksPerSecond == moment.offsetTicks / current.timing.timebase.ticksPerSecond,
                      (ticks % clock.ticksPerSecond) * current.timing.timebase.ticksPerSecond
                        == (moment.offsetTicks % current.timing.timebase.ticksPerSecond) * clock.ticksPerSecond else {
                    throw failed("The assigned sketch differs from its preview, source bytes or chosen moment time.")
                }
                expectedFingerprint = saved.fingerprint
                try driver.record("native sketch assignment", fields: ["shotID": shot.id, "momentID": moment.id,
                    "imageSHA256": assigned.image.sha256, "sourceSHA256": sourceHash, "sourceTime": time])
            }
        }
    }

    private static func playMoments(_ board: StoryboardBundleSnapshot, editor: EditorViewModel, driver: ProductionVisualSourcesDriver) async throws {
        guard let shot = board.timing.shots.first, shot.moments.count >= 2,
              let first = shot.moments.first, let second = shot.moments.dropFirst().first,
              let firstImage = first.asset?.image, let secondImage = second.asset?.image,
              firstImage.sha256 != secondImage.sha256 else { throw failed("The two actual source moments need distinct decoded images.") }
        let timelineBefore = try FileDigest.sha256(of: PlanningWriterIO.json(editor.timeline))
        // The lazy Board may have unloaded this row while the sketch assignments scrolled to the last shot.
        try await driver.revealStoryboardMoment("storyboard.moment." + first.id, momentID: first.id,
                                                tiles: ProductionVisualSourcesDriver.storyboardTiles(board.timing.shots), fingerprint: board.fingerprint)
        try await driver.contextMenu("storyboard.moment." + first.id, path: ["Open in Animatic"], in: driver.window)
        try await driver.wait("first Animatic moment") { driver.text("animatic.image", in: driver.window) == first.id + ":" + firstImage.sha256 }
        try driver.capture("animatic-first-moment", target: driver.window)
        guard let playback = editor.storyboardAnimaticPlayback else { throw failed("The actual Animatic playback is missing.") }
        try await driver.click("animatic.play", in: driver.window)
        try await driver.wait("playback reaches second real sketch", seconds: board.timing.timebase.seconds(for: shot.durationTicks) + 5) {
            playback.isPlaying && driver.text("animatic.image", in: driver.window) == second.id + ":" + secondImage.sha256
        }
        try driver.capture("animatic-second-moment", target: driver.window)
        let playingWhenLeaving = playback.isPlaying
        guard playingWhenLeaving, playback.failure == nil else { throw failed("The Animatic stopped or failed before the native tab change.") }
        try await driver.segment("storyboard.view", title: "Board", titles: ["Board", "Animatic"], expected: "board", in: driver.window)
        try await driver.wait("leaving the playing Animatic stops its actual playback") {
            driver.text("storyboard.view", in: driver.window) == "board" && !playback.isPlaying && editor.storyboardAnimaticPlayback == nil
        }
        guard playback.failure == nil, playback.tick < playback.endTick else { throw failed("The Animatic failed or reached its natural end before the tab-change observation.") }
        try await driver.wait("Storyboard shown after the Animatic") {
            driver.state("storyboard.v2.workspace", in: driver.window) == true && driver.text("storyboard.v2.workspace", in: driver.window) != nil
        }
        let boardAfter = driver.text("storyboard.v2.workspace", in: driver.window) ?? ""
        let timelineAfter = try FileDigest.sha256(of: PlanningWriterIO.json(editor.timeline))
        guard boardAfter == board.fingerprint, timelineAfter == timelineBefore else { throw failed("Playing the Animatic changed the Storyboard or the cut.") }
        try driver.capture("animatic-left-stopped", target: driver.window)
        try driver.record("two moments within one shot", fields: ["shotID": shot.id,
            "firstImageSHA256": firstImage.sha256, "secondImageSHA256": secondImage.sha256,
            "boardFingerprintBefore": board.fingerprint, "boardFingerprintAfter": boardAfter,
            "timelineSHA256Before": timelineBefore, "timelineSHA256After": timelineAfter,
            "playingWhenLeaving": playingWhenLeaving, "stoppedAfterLeaving": !playback.isPlaying,
            "playbackDetached": editor.storyboardAnimaticPlayback == nil,
            "stoppedTick": playback.tick, "endTick": playback.endTick])
    }

    private static func editShotAndUndo(context: ProductionPlanningAcceptanceFixture.Context, shotID: String,
                                       driver: ProductionVisualSourcesDriver) async throws {
        let window = driver.window, editor = context.editor
        let before = try await readDraft(context)
        try await ProductionNativeDisclosureAcceptance.toggle("shot-planning.camera.disclosure." + shotID,
            content: "shot-planning.blocking." + shotID, expanded: true, driver: driver, in: window)
        let text = "Move the same subject across the pale background without changing the cut."
        try await driver.fill("shot-planning.blocking." + shotID, value: text, in: window)
        try await applyShot(shotID, context: context, driver: driver)
        let applied = try await readDraft(context)
        guard applied.header.revision > before.header.revision,
              applied.shots.first(where: { $0.shotID == shotID })?.camera.blocking == [text] else {
            throw failed("The native Shot Planning edit did not publish its exact blocking direction.")
        }
        try await ProductionNativeDisclosureAcceptance.toggle("shot-planning.camera.disclosure." + shotID,
            content: "shot-planning.blocking." + shotID, expanded: false, driver: driver, in: window)
        try await driver.wait("document receives Shot Planning Undo") { !(window.firstResponder is NSTextView) }
        guard !(window.firstResponder is NSTextView), editor.undoManager?.canUndo == true else {
            throw failed("Native Shot Planning Undo still targets a text editor or has no document revision.")
        }
        let revision = editor.engineStateRevision
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await driver.wait("native Shot Planning Undo", seconds: 30) { editor.engineStateRevision > revision && !busy(editor) }
        let undone = try await readDraft(context)
        guard undone.shots == before.shots, undone.header.revision > applied.header.revision,
              editor.undoManager?.canRedo == true else { throw failed("Native document Undo did not publish the preceding shot choices.") }
        let undoRevision = editor.engineStateRevision
        try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
        try await driver.wait("native Shot Planning Redo", seconds: 30) { editor.engineStateRevision > undoRevision && !busy(editor) }
        let redone = try await readDraft(context)
        guard redone.shots == applied.shots, redone.header.revision > undone.header.revision else {
            throw failed("Native document Redo did not restore the edited shot choices.")
        }
        try driver.record("native Shot Planning Undo and Redo", fields: ["shotID": shotID,
            "before": before.header.revision, "applied": applied.header.revision,
            "undone": undone.header.revision, "redone": redone.header.revision])
    }

    private static func applyShot(_ id: String, context: ProductionPlanningAcceptanceFixture.Context,
                                  driver: ProductionVisualSourcesDriver) async throws {
        try await driver.wait("shot changes enabled") { driver.state("shot-planning.apply." + id, in: driver.window) == true }
        let revision = context.editor.engineStateRevision
        try await driver.click("shot-planning.apply." + id, in: driver.window)
        try await driver.wait("shot changes committed", seconds: 30) {
            context.editor.engineStateRevision > revision && !busy(context.editor)
                && driver.state("shot-planning.source-mode." + id, in: driver.window) != nil
                && driver.state("shot-planning.apply." + id, in: driver.window) == nil
        }
    }

    /// The review shows the current revision, no operation holds the project and the phase check that follows has finished.
    static func reviewSettled(_ editor: EditorViewModel, in window: NSWindow) -> Bool {
        let readiness = editor.phaseApprovalReadiness
        return reviewSurfaceSettled(editor, in: window) && !busy(editor)
            && !readiness.isRefreshing && readiness.revision == editor.engineStateRevision
    }

    private static func reviewSurfaceSettled(_ editor: EditorViewModel, in window: NSWindow) -> Bool {
        let id = "render-review.loaded"
        guard WorkspaceUIAcceptance.probeFrame(identifier: id, in: window) != nil else { return true }
        return WorkspaceUIAcceptance.probeState(identifier: id, in: window) == true
            && WorkspaceUIAcceptance.probeText(identifier: id, in: window) == String(editor.engineStateRevision)
    }

    private static func busy(_ editor: EditorViewModel) -> Bool {
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return true }
        return editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) != nil
    }

    private static func sameBoardContents(_ lhs: StoryboardBundleSnapshot, _ rhs: StoryboardBundleSnapshot) -> Bool {
        lhs.storyboard.header.projectID == rhs.storyboard.header.projectID
            && lhs.storyboard.summary == rhs.storyboard.summary && lhs.storyboard.steps == rhs.storyboard.steps
            && lhs.causality.bindings == rhs.causality.bindings && lhs.timing.timebase == rhs.timing.timebase
            && lhs.timing.mode == rhs.timing.mode && lhs.timing.audio == rhs.timing.audio
            && lhs.timing.rangeStartTicks == rhs.timing.rangeStartTicks && lhs.timing.rangeDurationTicks == rhs.timing.rangeDurationTicks
            && lhs.timing.shots == rhs.timing.shots
    }

    private static func board(_ context: ProductionPlanningAcceptanceFixture.Context, requireVisuals: Bool = true) async throws -> StoryboardBundleSnapshot {
        let root = context.dataRoot
        return try await Task.detached { try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: requireVisuals) }.value
    }

    private static func readDraft(_ context: ProductionPlanningAcceptanceFixture.Context) async throws -> ShotPlanningDraftV1 {
        let root = context.dataRoot
        return try await Task.detached { try ProductionPlanningStoreV1.readShotPlanning(dataRoot: root,
            storyboard: PlanningWriterIO.storyboard(dataRoot: root)) }.value
    }

    private static func failed(_ message: String) -> GateBlocked { GateBlocked("Native V2 owner path: " + message) }
}
