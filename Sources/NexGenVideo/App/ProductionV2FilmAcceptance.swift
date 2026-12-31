import AppKit
import AVFoundation
import NexGenEngine

@MainActor
enum ProductionV2FilmAcceptance {
    static func run(context: ProductionPlanningAcceptanceFixture.Context, driver: ProductionVisualSourcesDriver,
                    output: URL, additionalAudio: ProductionV2AudioAcceptance.Selection? = nil, requiresReviewedTake: Bool = true,
                    requiresImportedPlacement: Bool = true, retainPictureTransform: Bool = false) async throws -> [String: Any] {
        let editor = context.editor, root = context.dataRoot, window = driver.window
        try await ProductionV2PlanningAcceptance.selectPhase("render", context: context, driver: driver)
        try await driver.wait("all native selections can be assembled", seconds: 30) {
            driver.text("production.assembly.state", in: window) == "ready"
                && driver.state("production.assembly.build", in: window) == true
        }
        let before = editor.timeline
        let songAnchor: (trackID: String, sha256: String)?
        if editor.declaredPluginBinding?.id == "musicvideo" {
            guard let id = editor.mediaManifest.songAnchorAssetId,
                  let asset = editor.mediaAssets.first(where: { $0.id == id }),
                  editor.mediaManifest.intakeRoleByAssetID[id] == "song" else {
                throw failed("The actual startup song anchor disappeared before assembly.")
            }
            let tracks = before.tracks.filter { $0.clips.contains { $0.mediaRef == id } }
            guard tracks.count == 1, let track = tracks.first, track.type == .audio,
                  !track.muted, track.clips.count == 1 else { throw failed("The actual startup song is not on one intact audio track.") }
            let url = asset.url
            songAnchor = (track.id, try await Task.detached { try FileDigest.sha256(of: url) }.value)
        } else { songAnchor = nil }
        try driver.capture("production-cut-ready", target: window)
        let plannedSeconds = Double(before.totalFrames) / Double(max(before.fps, 1))
        guard driver.text("production.assembly.failure", in: window) == nil else { throw failed("The production cut reports an earlier failure.") }
        try await driver.click("production.assembly.build", in: window)
        var assemblyFailure: String?
        try await driver.wait("native production cut completed", seconds: ceiling(90, filmSeconds: plannedSeconds, perFilmSecond: 0.5)) {
            if let failure = driver.text("production.assembly.failure", in: window) { assemblyFailure = failure; return true }
            if driver.text("production.assembly.busy", in: window) == nil, driver.text("production.assembly.state", in: window) == "blocked" {
                assemblyFailure = "The production cut is blocked."; return true
            }
            return editor.timeline != before && driver.text("production.assembly.state", in: window) == "assembled"
        }
        if let assemblyFailure { throw failed("The native production cut failed: " + assemblyFailure) }
        if requiresReviewedTake { try await ProductionAssemblyDriftAcceptance.run(context: context, driver: driver) }
        let assembled = try await PipelineProductionAssemblyController.capture(editor: editor)
        let proof = try await Task.detached {
            try PlanningWriterIO.read(ProductionPlanAssemblyProofV1.self,
                at: ProductionPlanAssemblyProofV1.relativePath, dataRoot: root)
        }.value
        guard assembled.state == .assembled, proof.placements.count >= 2,
              requiresReviewedTake || requiresImportedPlacement,
              (requiresReviewedTake
                ? proof.placements.contains(where: { $0.takeID != nil && $0.nativeRange != nil })
                : proof.placements.allSatisfy({ $0.takeID == nil && $0.nativeRange == nil })),
              !requiresImportedPlacement || proof.placements.contains(where: { $0.takeID == nil }) else {
            throw failed("The native assembly does not contain the required reviewed takes and imported placements.")
        }
        if !requiresImportedPlacement {
            try await Task.detached {
                guard Set(proof.placements.compactMap(\.takeID)).count == proof.placements.count else {
                    throw GateBlocked("Native V2 film: The all-generated film needs a distinct actual take for every shot.")
                }
                for placement in proof.placements {
                    let selected = try PipelineProductionRenderWriter.requireSelected(shotID: placement.shotID, dataRoot: root)
                    guard let range = selected.selection.nativeRange,
                          placement.takeID == selected.selection.takeID, placement.nativeRange == range,
                          placement.selectionReceipt == selected.reference, placement.output == selected.record.output else {
                        throw GateBlocked("Native V2 film: The assembled generated shot does not retain its exact native take and reviewed range.")
                    }
                }
            }.value
        }
        let receipt = try await Task.detached {
            try PlanningWriterIO.read(PipelineProductionAssemblyWriter.Receipt.self,
                at: PipelineProductionAssemblyWriter.receiptPath, dataRoot: root)
        }.value
        if let songAnchor {
            guard let song = proof.audio, song.trackID == songAnchor.trackID, song.source.sha256 == songAnchor.sha256,
                  song.startTicks == 0, song.sourceInTicks == 0, receipt.soundtrackTrackID == song.trackID,
                  let track = editor.timeline.tracks.first(where: { $0.id == song.trackID }),
                  track.type == .audio, !track.muted, track.clips.count == 1, track.clips[0].id == song.clipID,
                  Set(editor.timeline.tracks.filter { $0.type == .audio && !$0.muted }.flatMap(\.clips).map(\.id))
                    == Set([song.clipID] + (additionalAudio.map { [$0.clip.id] } ?? [])) else {
                throw failed("Assembly duplicated, moved or changed the original startup song instead of replacing its one track.")
            }
            let songClip = track.clips[0]
            guard let media = receipt.media.first(where: { $0.mediaID == songClip.mediaRef }),
                  try await mediaSHA256(songClip.mediaRef, editor: editor) == media.source.sha256 else {
                throw failed("The song clip plays another file than the prepared soundtrack.")
            }
            try driver.record("original Music Video song occurs once", fields: ["startupTrackID": songAnchor.trackID,
                "canonicalTrackID": song.trackID, "clipID": song.clipID, "sourceSHA256": song.source.sha256,
                "mediaRef": songClip.mediaRef, "durationFrames": songClip.durationFrames, "volume": songClip.volume,
                "startTicks": song.startTicks, "sourceInTicks": song.sourceInTicks, "durationTicks": song.durationTicks,
                "activeAudioClipCount": 1 + (additionalAudio == nil ? 0 : 1)])
        }
        if let additionalAudio {
            guard let track = editor.timeline.tracks.first(where: { $0.id == additionalAudio.trackID }),
                  track.type == .audio, !track.muted,
                  track.clips.first(where: { $0.id == additionalAudio.clip.id }) == additionalAudio.clip,
                  let layer = receipt.additionalAudio?.first(where: { $0.clipID == additionalAudio.clip.id }),
                  receipt.additionalAudio?.count == 1, layer.trackID == additionalAudio.trackID,
                  layer.source.sha256 == additionalAudio.sha256, layer.source.path == additionalAudio.path,
                  try await mediaSHA256(additionalAudio.clip.mediaRef, editor: editor) == additionalAudio.sha256 else {
                throw failed("Assembly did not preserve the actual natively inserted and levelled additional audio clip.")
            }
            try driver.record("native Music Video audio preserved by assembly", fields: ["clipID": additionalAudio.clip.id,
                "trackID": additionalAudio.trackID, "sourceSHA256": additionalAudio.sha256, "mediaRef": additionalAudio.clip.mediaRef,
                "startFrame": additionalAudio.clip.startFrame, "trimStartFrame": additionalAudio.clip.trimStartFrame,
                "durationFrames": additionalAudio.clip.durationFrames, "volume": additionalAudio.clip.volume])
        }
        try PlanningWriterIO.json(proof).write(to: output.appendingPathComponent("owner-v2-assembly.json"), options: .atomic)
        try driver.record("native production assembly", fields: ["fingerprint": assembled.fingerprint,
            "shotIDs": proof.placements.map(\.shotID), "clipIDs": proof.placements.map(\.clipID)])
        try await ProductionV2PlanningAcceptance.approve("render", artifact: PipelineLayout.renderManifestFile(phase: "final"),
            next: nil, context: context, driver: driver)
        try await driver.wait("approved production film surface", seconds: ceiling(30, filmSeconds: plannedSeconds, perFilmSecond: 0.5)) {
            driver.text("production.render.review-surface", in: window) == "film"
                && driver.state("sequence.build", in: window) == true
        }
        let finishing = retainPictureTransform
            ? try await ProductionPictureFinishingAcceptance.run(context: context, proof: proof, driver: driver, output: output) : nil
        let review = try await reviewFilm(context: context, driver: driver, proof: proof)
        if let finishing {
            guard review.timeline.sha256 == finishing.afterSHA256,
                  review.timeline.sha256 != finishing.beforeSHA256,
                  try FileDigest.sha256(of: PlanningWriterIO.json(editor.timeline)) == finishing.afterSHA256 else {
                throw failed("The film review is not bound to the retained native picture correction.")
            }
        }
        let style = try await reviewStyle(context: context, driver: driver)
        let result = try await export(context: context, driver: driver, proof: proof, review: review, output: output, finishing: finishing)
        return result.merging(["reviewedBoundaries": review.cutFrames, "reviewFilmSHA256": review.reel.sha256,
            "styleFingerprint": style.fingerprint, "styleFindingCount": style.findings.count]) { _, new in new }
    }

    private static func mediaSHA256(_ id: String, editor: EditorViewModel) async throws -> String? {
        guard let url = editor.mediaAssets.first(where: { $0.id == id })?.url else { return nil }
        return try await Task.detached { try FileDigest.sha256(of: url) }.value
    }

    private static func reviewFilm(context: ProductionPlanningAcceptanceFixture.Context,
                                   driver: ProductionVisualSourcesDriver,
                                   proof: ProductionPlanAssemblyProofV1) async throws -> ProductionSequenceReviewV2 {
        let editor = context.editor, window = driver.window, root = context.dataRoot
        let board = try await Task.detached { try PlanningWriterIO.storyboard(dataRoot: root) }.value
        let interval = try ProductionPlanAssemblyV1.outputInterval(proof: proof, timing: board.timing)
        let duration = try ProductionPlanAssemblyV1.coveringFrameCount(for: interval.durationTicks, timebase: proof.timebase)
        let fps = proof.timebase.framesPerSecond
        guard duration > 0, duration < Int64(Int.max), fps > 0 else { throw failed("The planned film has no bounded frame interval.") }
        let frames = Int(duration)
        let cuts = try proof.placements.dropFirst().map {
            Int(try ProductionPlanAssemblyV1.frameIndex(for: $0.startTicks - interval.startTicks, timebase: proof.timebase))
        }.filter { $0 > 0 && $0 < frames }
        guard !cuts.isEmpty else { throw failed("The owner film acceptance requires an actual picture boundary.") }
        let draft = editor.productionSequenceReviewDraft, priorOperation = draft.operationID
        try await driver.click("sequence.build", in: window)
        var reviewFailure: String?
        try await driver.wait("actual review movie decoded", seconds: ceiling(90, filmSeconds: Double(frames) / fps, perFilmSecond: 2)) {
            if draft.operationID != priorOperation, !draft.busy, draft.message != ProductionSequenceReviewView.reviewReadyMessage {
                reviewFailure = draft.message ?? "The review build ended without a result."; return true
            }
            if ProductionNativePlaybackAcceptance.player("sequence.player", in: window)?.currentItem?.status == .failed {
                reviewFailure = "The review movie could not be decoded."; return true
            }
            return driver.text("sequence.message", in: window) == ProductionSequenceReviewView.reviewReadyMessage
                && ProductionNativePlaybackAcceptance.player("sequence.player", in: window)?.currentItem?.status == .readyToPlay
                && driver.state("sequence.whole", in: window) == false
        }
        if let reviewFailure { throw failed("The review film was not built: " + reviewFailure) }
        guard let player = ProductionNativePlaybackAcceptance.player("sequence.player", in: window),
              player.currentTime().seconds < 1 / fps,
              let item = player.currentItem else { throw failed("The new film did not open at its first frame.") }
        let decodedDuration = try await item.asset.load(.duration)
        guard abs(decodedDuration.seconds - Double(frames) / fps) <= 1 / fps else {
            throw failed("The visible review film does not span the planned output interval.")
        }
        try await driver.reveal("sequence.play", in: window)
        try driver.visible(["sequence.play", "sequence.pause"], in: window)
        try driver.capture("review-film-first-frame", target: window)
        try await driver.click("sequence.play", in: window)
        try await driver.wait("whole film playback started") { player.rate > 0 && player.currentTime().seconds > 0 }
        try await driver.wait("whole film reached its final frame", seconds: decodedDuration.seconds + 10) {
            player.currentTime().seconds >= Double(frames - 1) / fps
        }
        try await driver.click("sequence.pause", in: window)
        try await driver.click("sequence.whole", in: window, enabled: false)
        try await driver.wait("whole film explicitly confirmed") { driver.state("sequence.whole", in: window) == true }
        try driver.record("complete native film playback", fields: ["firstFrame": 0, "endFrame": frames,
            "observedSeconds": player.currentTime().seconds, "decodedSeconds": decodedDuration.seconds])
        try await openFindingForm(driver: driver)
        try await driver.picker("sequence.severity", title: "Info", expected: SequenceReviewSeverityV1.info.rawValue, in: window)
        try await driver.picker("sequence.action", title: "Accept", expected: SequenceReviewActionV1.accept.rawValue, in: window)
        let wholeObservation = "The complete native V2 film played from its first to last frame; picture and the intended source sound were checked."
        try await addFinding(start: 0, end: frames, observation: wholeObservation, draft: draft, driver: driver)
        let draftText = "Keep this unrecorded observation while inspecting the timeline."
        try await openFindingForm(driver: driver)
        try await driver.fill("sequence.evidence", value: draftText, in: window)
        guard let content = window.contentView,
              let unsavedOpen = AppNativeMenuAcceptance.views(content).compactMap({ $0 as? AppRelaunchClickProbeView })
                .compactMap({ $0.identifier?.rawValue }).first(where: { $0.hasPrefix("sequence.finding.open.") }) else {
            throw failed("The unsaved film finding has no native navigation action.")
        }
        try await driver.click(unsavedOpen, in: window)
        try await driver.wait("unrecorded film finding opens timeline", seconds: ceiling(60, filmSeconds: Double(frames) / fps, perFilmSecond: 0.5)) {
            editor.workspaceFocus == .postproduction
        }
        try await driver.click("editor.workspace.production", in: window, enabled: false)
        try await ProductionV2PlanningAcceptance.selectPhase("render", context: context, driver: driver)
        try await driver.wait("unrecorded film review survives timeline round trip") {
            ProductionNativePlaybackAcceptance.player("sequence.player", in: window) === player
                && driver.state("sequence.whole", in: window) == true
                && driver.text("sequence.evidence", in: window) == draftText
                && driver.state(unsavedOpen, in: window) == true
        }
        try await driver.fill("sequence.evidence", value: "", in: window)
        try driver.record("unrecorded film review preserved", fields: ["samePlayer": true,
            "wholePlaybackRetained": true, "draftObservationRetained": true, "findingAction": unsavedOpen])
        for cut in cuts {
            // The inspected range is read from the form.
            try await openFindingForm(driver: driver)
            try await driver.picker("sequence.cut", title: ProductionSequenceReviewView.boundaryTitle(cut), expected: String(cut), in: window)
            try await driver.click("sequence.inspect-boundary", in: window)
            let start = max(0, cut - Int(fps.rounded(.up))), end = min(frames, cut + Int(fps.rounded(.up)))
            try await driver.wait("picture boundary seek completed") {
                abs(player.currentTime().seconds - Double(start) / fps) <= 1 / fps
                    && driver.text("sequence.start", in: window) == String(start)
                    && driver.text("sequence.end", in: window) == String(end)
            }
            try await driver.click("sequence.play", in: window)
            try await driver.wait("picture boundary actually played", seconds: Double(end - start) / fps + 5) {
                player.currentTime().seconds >= Double(end - 1) / fps
            }
            try await driver.click("sequence.pause", in: window)
            try await addFinding(start: start, end: end,
                observation: "The actual cut at frame \(cut) and both adjacent pictures were played and accepted.", draft: draft, driver: driver)
            try driver.capture("review-boundary-\(cut)", target: window)
        }
        if draft.snapshot?.input.cutScope == nil {
            try await driver.click("sequence.adjacent", in: window, enabled: false)
            try await driver.wait("all picture boundaries explicitly confirmed") { driver.state("sequence.adjacent", in: window) == true }
        } else {
            try await decideCuts(draft: draft, cuts: cuts, driver: driver)
        }
        var performanceChecks: [ProductionMusicCoverageRequirementV2] = []
        if editor.declaredPluginBinding?.id == "musicvideo" {
            performanceChecks = try await Task.detached {
                try ProductionMusicCoverageRequirementV2.requirements(for: MusicvideoProductionExtensionStoreV2.requireCurrent(
                    projection: ProductionPlanningLineageV2.projection(dataRoot: root), dataRoot: root))
            }.value
        }
        for requirement in performanceChecks {
            guard requirement.id.hasPrefix("performance."), requirement.roleID == CoreReferenceInputSlotIDV1.audioTiming else {
                throw failed("This timing-only native scenario cannot attest an untested performer or mouth requirement.")
            }
            try await driver.click("sequence.music.visible." + requirement.id, in: window, enabled: false)
            try await driver.wait("native timing requirement marked visible") { driver.state("sequence.music.visible." + requirement.id, in: window) == true }
            try await driver.fill("sequence.music.start." + requirement.id, value: "0", in: window)
            try await driver.fill("sequence.music.end." + requirement.id, value: String(frames), in: window)
            try await driver.fill("sequence.music.evidence." + requirement.id,
                value: "Played both actual shots with the original song. The timing-only test shape continues across the cut; provider song audio is muted.", in: window)
        }
        try await driver.click("sequence.record", in: window)
        try await driver.wait("native film review persisted", seconds: ceiling(60, filmSeconds: Double(frames) / fps, perFilmSecond: 0.5)) {
            driver.text("sequence.message", in: window) == "Film review recorded for the current cut."
        }
        let timeline = editor.timeline, resolver = editor.mediaResolver.snapshot()
        let review = try await Task.detached {
            try PipelineProductionSequenceReviewStore.requireCurrent(dataRoot: root, timeline: timeline, resolver: resolver)
        }.value
        guard review.durationFrames == frames, review.cutFrames == cuts,
              review.wholePlaybackCompleted, review.adjacentPairCompleted,
              review.findings.count == cuts.count + 1,
              Set(review.musicCoverage.map(\.id)) == Set(performanceChecks.map(\.id)),
              review.musicCoverage.allSatisfy({ $0.visible && $0.startFrame == 0 && $0.endFrame == frames }),
              review.findings.first?.evidence == wholeObservation,
              review.findings.allSatisfy({ $0.severity == .info && $0.recommendedAction == .accept && $0.provenance.kind == .nativeUser }),
              Set(review.findings.filter { $0.scope == .adjacentPair }.map(\.startFrame))
                == Set(cuts.map { max(0, $0 - Int(fps.rounded(.up))) }) else {
            throw failed("The saved native review differs from the film, boundary observations or explicit decisions.")
        }
        try driver.capture("review-film-saved", target: window)
        guard let finding = review.findings.first(where: { $0.scope == .adjacentPair }) else {
            throw failed("The native film review has no cut finding to open.")
        }
        let outputStart = Int(try ProductionPlanAssemblyV1.frameIndex(for: interval.startTicks, timebase: proof.timebase))
        let first = outputStart + finding.startFrame, last = outputStart + finding.endFrame
        let expectedClips = Set(timeline.tracks.flatMap(\.clips).filter { $0.startFrame < last && $0.endFrame > first }.map(\.id))
        guard !expectedClips.isEmpty else { throw failed("The observed cut has no actual timeline clips.") }
        try await driver.click("editor.workspace.postproduction", in: window, enabled: false)
        let findingControl = "sequence.finding.open." + finding.id
        // The split is rebuilt on a later main-queue pass; until then the cockpit still shows the same finding row.
        func postproductionShowsFinding() -> Bool {
            guard let root = window.contentView else { return false }
            let views = AppNativeMenuAcceptance.views(root)
            let rows = views.filter {
                $0 is AppRelaunchClickProbeView && $0.identifier?.rawValue == findingControl && !$0.isHiddenOrHasHiddenAncestor
            }
            return rows.count == 1 && views.contains { view in
                (view as? NSSplitView)?.autosaveName == "editor.workspace.postproduction.root.v1"
                    && !view.isHiddenOrHasHiddenAncestor && rows[0].isDescendant(of: view)
            }
        }
        do {
            try await driver.wait("postproduction review restored") {
                editor.workspaceFocus == .postproduction && driver.state(findingControl, in: window) == true && postproductionShowsFinding()
            }
        } catch {
            let views = window.contentView.map(AppNativeMenuAcceptance.views) ?? []
            let rows = views.filter { $0 is AppRelaunchClickProbeView && $0.identifier?.rawValue == findingControl }
            try? driver.record("postproduction review not restored", fields: ["workspace": String(describing: editor.workspaceFocus),
                "state": driver.state(findingControl, in: window).map { $0 as Any } ?? NSNull(), "rows": rows.count,
                "shownRows": rows.filter { !$0.isHiddenOrHasHiddenAncestor }.count,
                "shownSplits": views.compactMap { $0 as? NSSplitView }.filter { !$0.isHiddenOrHasHiddenAncestor }.map { $0.autosaveName ?? "" },
                "maximized": editor.presentedMaximizedPanel.map { String(describing: $0) as Any } ?? NSNull()])
            throw error
        }
        try await driver.waitForPresentation(of: window, control: findingControl)
        let originalZoom = editor.zoomScale
        defer { editor.zoomScale = originalZoom }
        editor.zoomScale = Zoom.max
        func timelineView() -> TimelineView? {
            window.contentView.flatMap { AppNativeMenuAcceptance.views($0).compactMap { $0 as? TimelineView }
                .first(where: { !$0.isHiddenOrHasHiddenAncestor }) }
        }
        try await driver.wait("zoomed timeline has offscreen content") {
            guard let view = timelineView(), let scroll = view.enclosingScrollView else { return false }
            return view.bounds.width > scroll.contentView.bounds.width * 2
        }
        guard let view = timelineView(), let scroll = view.enclosingScrollView else { throw failed("The native timeline is missing.") }
        let beforeBounds = scroll.contentView.bounds
        let targetX = view.geometry.xForFrame(first)
        let farX = targetX < beforeBounds.width ? view.bounds.width - beforeBounds.width : 0
        scroll.contentView.scroll(to: NSPoint(x: farX, y: beforeBounds.origin.y))
        scroll.reflectScrolledClipView(scroll.contentView)
        guard targetX < view.visibleRect.minX || targetX > view.visibleRect.maxX else {
            throw failed("The finding navigation fixture did not place its target offscreen.")
        }
        try await driver.click(findingControl, in: window)
        try await driver.wait("film finding opens its exact timeline range", seconds: ceiling(60, filmSeconds: Double(frames) / fps, perFilmSecond: 0.5)) {
            editor.workspaceFocus == .postproduction && editor.activePreviewTab == .timeline
                && editor.currentFrame == first && editor.selectedClipIds == expectedClips
                && editor.selectedTimelineRange == TimelineRangeSelection(startFrame: first, endFrame: last)
        }
        try await driver.wait("finding start is visible in the actual timeline viewport") {
            guard let view = timelineView(),
                  let track = timeline.tracks.firstIndex(where: { $0.clips.contains { expectedClips.contains($0.id) } }) else { return false }
            let point = NSPoint(x: view.geometry.xForFrame(first),
                y: view.geometry.trackY(at: track) + view.geometry.trackHeight(at: track) / 2)
            return GenericNLEAcceptance.pointerViewport(view, belowRuler: true).contains(point)
        }
        let navigationTimelineUnchanged = editor.timeline == timeline
        guard navigationTimelineUnchanged, !editor.isPlaying,
              editor.inspectedObject == editor.selectionInspectedObject else {
            throw failed("Opening a film finding changed the cut or retained an unrelated inspector selection.")
        }
        try driver.capture("review-finding-timeline", target: window)
        try driver.record("native finding timeline navigation", fields: ["findingID": finding.id,
            "startFrame": first, "endFrame": last, "clipIDs": expectedClips.sorted(), "timelineUnchanged": navigationTimelineUnchanged])
        guard let track = timeline.tracks.firstIndex(where: { !$0.clips.isEmpty }) else { throw failed("The reviewed cut is empty.") }
        var changed = timeline
        changed.tracks[track].clips[0].opacity = timeline.tracks[track].clips[0].opacity == 1 ? 0.5 : 1
        editor.timeline = changed
        try await driver.wait("changed cut disables finding navigation") {
            driver.state("sequence.finding.open." + finding.id, in: window) == false
        }
        editor.timeline = timeline
        try await driver.click("editor.workspace.production", in: window, enabled: false)
        try await ProductionV2PlanningAcceptance.selectPhase("render", context: context, driver: driver)
        try await driver.wait("return to unchanged cut loads its persisted review",
            seconds: ceiling(30, filmSeconds: Double(frames) / fps, perFilmSecond: 0.5)) {
            driver.state("sequence.finding.open." + finding.id, in: window) == true
                && driver.state("sequence.whole", in: window) == true
                && editor.productionSequenceReviewDraft.snapshot?.reel == review.reel
                && editor.productionSequenceReviewDraft.findings == review.findings
                && !editor.productionSequenceReviewDraft.stale
        }
        let reopenTimelineUnchanged = editor.timeline == timeline
        guard reopenTimelineUnchanged else { throw failed("Reopening the persisted film review changed its cut.") }
        try driver.record("stale draft replaced by current persisted review", fields: ["sameReelSHA256": review.reel.sha256,
            "recordedFindingsRestored": editor.productionSequenceReviewDraft.findings == review.findings
                && !editor.productionSequenceReviewDraft.stale,
            "timelineUnchanged": reopenTimelineUnchanged])
        return review
    }

    private static func decideCuts(draft: ProductionSequenceReviewView.Draft, cuts: [Int],
                                   driver: ProductionVisualSourcesDriver) async throws {
        let window = driver.window
        guard draft.cuts.map(\.cut.cutFrame) == cuts, draft.cuts.allSatisfy({ $0.verdict == .open && $0.measurement != nil }) else {
            throw failed("The film review does not list every actual cut as measured and undecided.")
        }
        guard driver.state("sequence.record", in: window) == false else { throw failed("Undecided cuts can be recorded.") }
        if let lost = draft.snapshot?.input.cutScope?.lostResults.first { throw failed("The edit drops a required result. " + lost.message) }
        for row in draft.cuts {
            let key = String(row.cut.cutFrame)
            guard row.canBeCleared(plan: draft.snapshot?.input.cutScope?.plan) else {
                throw failed("The cut at frame \(key) repeats almost the same picture (similarity \(row.measurement?.similarity ?? 0)).")
            }
            if driver.state("sequence.cut.light." + key, in: window) != nil {
                try await driver.click("sequence.cut.light." + key, in: window, enabled: false)
            }
            try await driver.picker("sequence.cut.verdict." + key, title: "Clear",
                expected: ProductionCutChecksV1.Verdict.clear.rawValue, in: window)
            try await driver.fill("sequence.cut.observation." + key,
                value: "Both pictures at frame \(key) were played; the shape and the light change as this fixture intends.", in: window)
        }
        for mirror in draft.mirrors {
            for point in ProductionCutChecksV1.MirrorPoint.allCases {
                try await driver.click("sequence.mirror." + point.rawValue + "." + mirror.id, in: window, enabled: false)
            }
            try await driver.fill("sequence.mirror.observation." + mirror.id,
                value: "One plain shape on a pale wall; nothing in the picture has a side.", in: window)
        }
        try await driver.wait("every cut decided") { draft.cuts.allSatisfy { $0.verdict == .clear } && draft.mirrors.allSatisfy(\.isAnswered) }
        try driver.capture("review-cuts-decided", target: window)
    }

    private static func reviewStyle(context: ProductionPlanningAcceptanceFixture.Context,
                                    driver: ProductionVisualSourcesDriver) async throws -> TimelineStyleReview {
        let editor = context.editor, window = driver.window, root = context.dataRoot
        let timeline = editor.timeline
        guard let snapshot = try await TimelineStyleReview.capture(timeline: timeline, resolver: editor.mediaResolver.snapshot()),
              !snapshot.style.criteria.isEmpty else { throw failed("The film has no required Production Design criteria.") }
        guard (try? TimelineStyleReview.requireCurrent(snapshot)) == nil else { throw failed("The fixture preapproved the timeline style.") }
        try await ProductionV2PlanningAcceptance.selectPhase("production_design", context: context, driver: driver)
        // The approved style section starts collapsed; its timeline review is reached by expanding it.
        try await driver.wait("production style section shown") { driver.text("style.disclosure", in: window) != nil }
        if driver.text("style.disclosure", in: window) == "collapsed" {
            try await driver.click("style.disclosure", in: window, enabled: false)
            try await driver.wait("production style section expanded") { driver.text("style.disclosure", in: window) == "expanded" }
        }
        try await driver.click("style.begin", in: window)
        let filmSeconds = Double(timeline.totalFrames) / Double(max(timeline.fps, 1))
        // Beginning and recording the style review each re-hash every source of the cut.
        try await driver.wait("unreviewed timeline style is blocked", seconds: ceiling(10, filmSeconds: filmSeconds, perFilmSecond: 0.5)) {
            driver.state("style.record", in: window) == false
        }
        var observations: [String: String] = [:]
        for criterion in snapshot.style.criteria {
            guard snapshot.targetsByCriterion[criterion.auditKey]?.isEmpty == false else {
                throw failed("No actual cut evidence supports the style criterion " + criterion.auditKey)
            }
            let observation = "Frames 0–\(timeline.totalFrames): the full played cut uses simplified moving geometric source footage. Its deviation from ‘\(criterion.expected)’ is explicitly accepted for this deterministic fixture."
            observations[criterion.auditKey] = observation
            try await driver.picker("style.choice." + criterion.auditKey, title: "Accept observed deviation",
                expected: "accepted_deviation", in: window)
            try await driver.fill("style.observation." + criterion.auditKey, value: observation, in: window)
            try driver.capture("style-finding-" + criterion.auditKey, target: window)
        }
        try await driver.click("style.record", in: window)
        try await driver.wait("exact timeline style persisted", seconds: ceiling(30, filmSeconds: filmSeconds, perFilmSecond: 0.5)) {
            driver.text("style.message", in: window) == "Review recorded for this exact cut. Any change to the cut, source media or style requires another review."
        }
        let review = try await Task.detached {
            try TimelineStyleReview.requireCurrent(snapshot)
            return try JSONDecoder().decode(TimelineStyleReview.self,
                from: Data(contentsOf: root.appendingPathComponent(TimelineStyleReview.relativePath)))
        }.value
        guard editor.timeline == timeline, review.fingerprint == snapshot.fingerprint,
              review.findings.count == snapshot.style.criteria.count,
              review.findings.allSatisfy({ $0.acceptedDeviation && !$0.evidenceReferences.isEmpty
                && observations.values.contains($0.observation) }) else {
            throw failed("The native style findings lost their exact cut, image/audio evidence or observations.")
        }
        try driver.record("native timeline style", fields: ["fingerprint": review.fingerprint,
            "criteria": snapshot.style.criteria.map(\.auditKey), "findingCount": review.findings.count])
        return review
    }

    private static func openFindingForm(driver: ProductionVisualSourcesDriver) async throws {
        guard driver.text("sequence.evidence", in: driver.window) == nil else { return }
        try await driver.click("sequence.finding.new", in: driver.window)
        try await driver.wait("film finding form opened") { driver.text("sequence.evidence", in: driver.window) != nil }
    }

    private static func addFinding(start: Int, end: Int, observation: String, draft: ProductionSequenceReviewView.Draft,
                                   driver: ProductionVisualSourcesDriver) async throws {
        try await openFindingForm(driver: driver)
        try await driver.fill("sequence.start", value: String(start), in: driver.window)
        try await driver.fill("sequence.end", value: String(end), in: driver.window)
        try await driver.fill("sequence.evidence", value: observation, in: driver.window)
        try await driver.click("sequence.add", in: driver.window)
        try await driver.wait("typed film observation added") {
            driver.text("sequence.evidence", in: driver.window) == nil && draft.observation.isEmpty
                && draft.findings.last?.evidence == observation
                && draft.findings.last.map { driver.state("sequence.finding.open." + $0.id, in: driver.window) != nil } == true
        }
    }

    private static func export(context: ProductionPlanningAcceptanceFixture.Context, driver: ProductionVisualSourcesDriver,
                               proof: ProductionPlanAssemblyProofV1, review: ProductionSequenceReviewV2,
                               output: URL, finishing: ProductionPictureFinishingAcceptance.Receipt?) async throws -> [String: Any] {
        let editor = context.editor, window = driver.window, root = context.dataRoot
        guard let owner = editor.openWorkingCopyKey else { throw failed("The export owner closed.") }
        try await driver.click("editor.workspace.export", in: window, enabled: false)
        try await driver.wait("real Export workspace ready") { editor.workspaceFocus == .export && driver.state("export.start", in: window) == true }
        try await driver.picker("export.mode", title: "Video", expected: ExportMode.video.rawValue, in: window)
        try await driver.picker("export.target", title: "Master", expected: DeliveryTargetKindV1.master.rawValue, in: window)
        try await driver.picker("export.codec", title: "H.264", expected: VideoCodec.h264.rawValue, in: window)
        try await driver.picker("export.resolution", title: "720p", expected: ExportResolution.r720p.rawValue, in: window)
        guard driver.state("export.require-sequence", in: window) == true else { throw failed("The V2 export does not require its actual film review.") }
        if editor.activePreviewTab != .timeline {
            try await driver.click("export.artwork.show-film", in: window)
            try await driver.wait("canonical film selected for poster") { editor.activePreviewTab == .timeline }
        }
        let frame = min(max(0, editor.currentFrame), editor.timeline.totalFrames - 1)
        try await driver.click("export.artwork.frame", in: window)
        try await driver.wait("exact film frame selected as poster") {
            driver.text("export.artwork.selection", in: window) == "Film frame \(frame)"
        }
        let selectedPoster = driver.text("export.artwork.selection", in: window) ?? ""
        try driver.capture("export-settings-and-poster", target: window)
        try await driver.click("export.artwork.remove", in: window)
        try await driver.wait("poster removal is effective") { driver.text("export.artwork.selection", in: window) == "none" }
        let removedPoster = driver.text("export.artwork.selection", in: window) ?? ""
        try await driver.click("export.artwork.frame", in: window)
        try await driver.wait("poster explicitly restored") { driver.text("export.artwork.selection", in: window) == "Film frame \(frame)" }
        let restoredPoster = driver.text("export.artwork.selection", in: window) ?? ""
        let destination = output.appendingPathComponent("owner-v2-film.mp4")
        let prior = Set(ExportQueue.shared.jobs(ownerKey: owner).map(\.id))
        try await driver.click("export.start", in: window)
        try await driver.saveFile(destination, in: window)
        let filmSeconds = Double(review.durationFrames) / proof.timebase.framesPerSecond
        // Preparing delivery re-verifies the review and every source of the cut before the job is queued.
        try await driver.wait("native export enqueued", seconds: ceiling(30, filmSeconds: filmSeconds, perFilmSecond: 0.5)) {
            ExportQueue.shared.jobs(ownerKey: owner).contains { !prior.contains($0.id) }
        }
        let added = ExportQueue.shared.jobs(ownerKey: owner).filter { !prior.contains($0.id) }
        guard added.count == 1, let job = added.first else { throw failed("One native Export action did not produce exactly one queue job.") }
        try await driver.wait("delivery completed", seconds: ceiling(120, filmSeconds: filmSeconds, perFilmSecond: 2)) { job.status.isTerminal }
        guard job.status == .completed, job.canReveal, job.destinationURL?.standardizedFileURL.resolvingSymlinksInPath() == destination.standardizedFileURL.resolvingSymlinksInPath() else {
            throw failed(job.failure ?? "The chosen export did not complete.")
        }
        try await driver.click("export.history." + job.id, in: window)
        try await ExportOwnerAcceptanceSupport.openDetails(job.id, in: window, driver: driver)
        // Loading the delivery evidence re-hashes the delivered movie.
        try await driver.wait("real export QC and poster visible", seconds: ceiling(30, filmSeconds: filmSeconds, perFilmSecond: 0.5)) {
            driver.text("export.qc", in: window) == "passed"
                && driver.text("export.artwork.verified", in: window)?.count == 64
        }
        let id = job.id
        let evidence = try await Task.detached {
            let attempt = try PipelineDeliveryStore.loadAttempt(id: id, dataRoot: root)
            let artwork = try ExportArtwork.load(spec: attempt.spec, dataRoot: root, timelineSHA256: attempt.finishedTimelineSHA256)
            let finished = try Data(contentsOf: ProjectLocalFile.resolve(ProductionFinishedEvidence.currentPath, dataRoot: root))
            return (attempt, artwork, try FileDigest.sha256(of: destination),
                try FileDigest.sha256(of: ExportArtwork.outputURL(for: destination)),
                try FileDigest.sha256(of: root.appendingPathComponent(ProductionSequenceReviewV2.relativePath)),
                try JSONDecoder().decode(ProductionFinishedEvidence.self, from: finished), FileDigest.sha256(of: finished))
        }.value
        let expectsSound = try await sourcesHaveSound(proof: proof, dataRoot: root)
        guard let artwork = evidence.1 else { throw failed("The export has no saved poster selection.") }
        let movieHasSound = evidence.0.probeQC.map { $0.audioChannels > 0 }
        let checks: [(name: String, holds: Bool)] = [
            ("export succeeded", evidence.0.status == .succeeded),
            ("output check passed", evidence.0.probeQC?.passed == true),
            ("sound of the movie matches its sources", movieHasSound == expectsSound),
            ("finished film timeline", evidence.5.timelineSHA256 == evidence.0.finishedTimelineSHA256),
            ("finished film review path", evidence.5.review.path == ProductionSequenceReviewV2.relativePath),
            ("finished film review bytes", evidence.5.review.sha256 == evidence.4),
            ("movie bytes", evidence.0.outputSHA256 == evidence.2),
            ("reviewed timeline", evidence.0.finishedTimelineSHA256 == review.timeline.sha256),
            ("poster frame", artwork.selection.source == .filmFrame && artwork.selection.frame == frame),
            ("poster timeline", artwork.selection.timelineSHA256 == review.timeline.sha256),
            ("poster bytes", artwork.pngSHA256 == evidence.3),
            ("shown poster", driver.text("export.artwork.verified", in: window) == artwork.pngSHA256),
            ("shown film", driver.text("export.film-binding", in: window) == review.timeline.sha256)]
        let differing = checks.filter { !$0.holds }.map(\.name)
        guard differing.isEmpty else {
            throw failed("Export history, QC, movie, poster and actual reviewed film do not share the same immutable inputs: "
                + differing.joined(separator: ", ") + ".")
        }
        var rejection: [String: Any] = ["initial": try await recheck(expected: "passed", filmSeconds: filmSeconds, driver: driver)]
        for (url, label) in [(destination, "movie"), (ExportArtwork.outputURL(for: destination), "poster")] {
            let original = try await Task.detached { try Data(contentsOf: url) }.value
            guard !original.isEmpty else { throw failed("The delivered " + label + " is empty.") }
            var changed = original
            changed[changed.startIndex] ^= 1
            let altered = changed
            try await Task.detached { try altered.write(to: url, options: .atomic) }.value
            do {
                var rejected = try await recheck(expected: "failed", filmSeconds: filmSeconds, driver: driver)
                guard let error = driver.text("export.qc.error", in: window), !error.isEmpty,
                      driver.text("export.qc", in: window) == nil else {
                    throw failed("Changed " + label + " bytes retained a successful output check.")
                }
                rejected["error"] = error
                try driver.capture("changed-" + label + "-rejected", target: window)
                try await Task.detached { try original.write(to: url, options: .atomic) }.value
                let restored = try await recheck(expected: "passed", filmSeconds: filmSeconds, driver: driver)
                let restoredSHA256 = try await Task.detached { try FileDigest.sha256(of: url) }.value
                rejection[label] = ["originalSHA256": FileDigest.sha256(of: original), "changedSHA256": FileDigest.sha256(of: altered),
                    "restoredSHA256": restoredSHA256, "rejected": rejected, "restored": restored] as [String: Any]
            } catch {
                try await Task.detached { try original.write(to: url, options: .atomic) }.value
                throw error
            }
        }
        try driver.record("native delivery byte changes rejected", fields: rejection)
        try await driver.reveal("export.artwork.verified", in: window)
        try await ExportOwnerAcceptanceSupport.showPoster(id, sha256: artwork.pngSHA256, in: window, driver: driver)
        try driver.capture("export-verified-movie-and-poster", target: window)
        let decoded = try await ProductionV2MovieAcceptance.verify(output: destination, proof: proof,
            review: review, dataRoot: root, timeline: editor.timeline, resolver: editor.mediaResolver.snapshot(),
            expectsSound: expectsSound, mirroredClipID: finishing?.clipID)
        try PlanningWriterIO.json(evidence.0).write(to: output.appendingPathComponent("owner-v2-delivery.json"), options: .atomic)
        try await Task.detached {
            let bytes = try Data(contentsOf: ProjectLocalFile.requireHash(evidence.4,
                at: ProductionSequenceReviewV2.relativePath, dataRoot: root))
            try bytes.write(to: output.appendingPathComponent("owner-v2-film-review.json"), options: .atomic)
            let finished = try Data(contentsOf: ProjectLocalFile.requireHash(evidence.6,
                at: ProductionFinishedEvidence.currentPath, dataRoot: root))
            try finished.write(to: output.appendingPathComponent("owner-v2-finished-evidence.json"), options: .atomic)
        }.value
        try driver.record("actual exported movie and poster", fields: ["jobID": id, "outputSHA256": evidence.2,
            "posterSHA256": evidence.3, "timelineSHA256": review.timeline.sha256, "filmReviewSHA256": evidence.4])
        var result: [String: Any] = ["movie": destination.lastPathComponent,
            "outputSHA256": evidence.2, "posterSHA256": evidence.3, "decodedMedia": decoded, "expectsSound": expectsSound,
            "posterSelection": ["frame": frame, "selected": selectedPoster, "removed": removedPoster, "restored": restoredPoster] as [String: Any],
            "outputChangeRejection": rejection]
        if let finishing { result["pictureFinishing"] = finishing.evidence }
        return result
    }

    /// Read from the placed files, not from the timeline: a cut that lost its sound must not count as a silent film.
    private static func sourcesHaveSound(proof: ProductionPlanAssemblyProofV1, dataRoot: URL) async throws -> Bool {
        if proof.audio != nil { return true }
        return try await Task.detached {
            for placement in proof.placements where placement.sourceKind == .video {
                let source = try ProjectLocalFile.requireHash(placement.output.sha256, at: placement.output.path, dataRoot: dataRoot)
                let tracks = try await AVURLAsset(url: source).loadTracks(withMediaType: .audio)
                if !tracks.isEmpty { return true }
            }
            return false
        }.value
    }

    private static func recheck(expected: String, filmSeconds: Double, driver: ProductionVisualSourcesDriver) async throws -> [String: Any] {
        let window = driver.window
        try await driver.wait("current file verification settled") { driver.state("export.qc.verification", in: window) == true }
        guard let value = driver.text("export.qc.verification", in: window),
              let first = value.split(separator: ":").first, let revision = Int(first) else {
            throw failed("The file-verification revision is unavailable.")
        }
        try await driver.click("export.qc.recheck", in: window)
        // Each recheck re-hashes the delivered movie; its result rows can update after the verification probe.
        try await driver.wait("native output recheck " + expected, seconds: ceiling(30, filmSeconds: filmSeconds, perFilmSecond: 0.5)) {
            guard driver.state("export.qc.verification", in: window) == true,
                  driver.text("export.qc.verification", in: window) == "\(revision + 1):" + expected else { return false }
            return expected == "passed" ? driver.text("export.qc", in: window) == "passed"
                : driver.text("export.qc", in: window) == nil && driver.text("export.qc.error", in: window)?.isEmpty == false
        }
        guard let observed = driver.text("export.qc.verification", in: window),
              let separator = observed.firstIndex(of: ":"), let current = Int(observed[..<separator]) else {
            throw failed("The file-verification result is unavailable.")
        }
        return ["revision": current, "result": String(observed[observed.index(after: separator)...])]
    }

    /// Hang ceiling for work that grows with the film; the product's own terminal state ends the wait earlier.
    static func ceiling(_ base: Double, filmSeconds: Double, perFilmSecond: Double) -> Double {
        base + (filmSeconds.isFinite ? max(0, filmSeconds) : 0) * perFilmSecond
    }

    private static func failed(_ message: String) -> GateBlocked { GateBlocked("Native V2 film: " + message) }
}
