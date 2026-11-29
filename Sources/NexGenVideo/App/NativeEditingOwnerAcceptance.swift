import AppKit
import AVFoundation
import CryptoKit
import ImageIO
import NexGenEngine

@MainActor
enum NativeEditingOwnerAcceptance {
    static func run(editor: EditorViewModel, window: NSWindow, directory: URL,
                    driver: ProductionVisualSourcesDriver) async throws -> [String: Any] {
        let fixture = ProcessInfo.processInfo.environment["NGV_FILE_DIALOG_TEST_CASE"] == "appnle"
            ? directory.appendingPathComponent("Moving shapes with tone.mov") : nil
        let sourceA = try await ProductionPlanningAcceptanceFixture.makeSourceVideo(destination: fixture)
        let sourceB = directory.appendingPathComponent("Second moving source.mov")
        try await FullflowAcceptanceFixture.writeVideo(to: sourceB, duration: 8, fps: 30, warm: false)
        try await workspace(.media, editor: editor, window: window, driver: driver)
        for url in [sourceA, sourceB] {
            let before = editor.mediaAssets.count
            try await driver.chooseFile(url, in: window, trigger: "media.action.Import")
            try await driver.wait("native source import", seconds: 30) { editor.mediaAssets.count == before + 1 }
        }
        guard editor.timeline.tracks.flatMap(\.clips).isEmpty,
              let a = editor.mediaAssets.first(where: { $0.userFacingFilename == sourceA.lastPathComponent }), a.hasAudio,
              let b = editor.mediaAssets.first(where: { $0.userFacingFilename == sourceB.lastPathComponent }) else {
            throw GateBlocked("Native source import did not retain two independent media candidates and the actual audio stream.")
        }
        try await workspace(.edit, editor: editor, window: window, driver: driver)
        try await driver.click("media.asset." + a.id, in: window)
        let fps = editor.timeline.fps
        let claims = AcceptanceClaims()
        try await sourceSeek(fps, editor: editor, window: window, driver: driver)
        try await driver.click("source.in." + a.id, in: window)
        try await sourceSeek(5 * fps, editor: editor, window: window, driver: driver)
        try await driver.click("source.out." + a.id, in: window)
        try await claims.wait("sourceMemoryAndHistory", "actual first source range", driver: driver) { editor.sourceFrameRange(for: a) == fps..<(5 * fps) }
        try await sourceSeek(2 * fps, editor: editor, window: window, driver: driver)
        try await driver.click("media.asset." + b.id, in: window)
        try await sourceSeek(2 * fps, editor: editor, window: window, driver: driver)
        try await driver.click("source.in." + b.id, in: window)
        try await sourceSeek(3 * fps, editor: editor, window: window, driver: driver)
        try await driver.click("source.out." + b.id, in: window)
        try await driver.click("media.asset." + a.id, in: window)
        try await claims.wait("sourceMemoryAndHistory", "source identity, position and independent In/Out restored", driver: driver) {
            editor.sourcePlayheadFrame == 2 * fps && editor.sourceFrameRange(for: a) == fps..<(5 * fps)
                && editor.sourceFrameRange(for: b) == (2 * fps)..<(3 * fps)
                && editor.selectedMediaAssetIds == [a.id] && editor.activePreviewTab.id == PreviewTab.mediaAssetTabId(for: a.id)
        }
        try await driver.contextMenu("preview.history", path: ["Previous Preview"], in: window)
        try await claims.wait("sourceMemoryAndHistory", "native previous source", driver: driver) { editor.activePreviewTab.id == PreviewTab.mediaAssetTabId(for: b.id) && editor.sourcePlayheadFrame == 3 * fps }
        try await driver.contextMenu("preview.history", path: ["Next Preview"], in: window)
        try await claims.wait("sourceMemoryAndHistory", "native next source", driver: driver) { editor.activePreviewTab.id == PreviewTab.mediaAssetTabId(for: a.id) && editor.sourcePlayheadFrame == 2 * fps }
        try driver.capture("source-memory", target: window)
        let captured = try await captureSource(a, frame: 2 * fps, editor: editor, window: window, directory: directory, driver: driver)
        try await driver.click("media.asset." + a.id, in: window)
        try await driver.click("source.insert." + a.id, in: window)
        let mismatch = try await driver.sheet("project.mismatch.keep", parent: window)
        try driver.visible(["project.mismatch.keep", "project.mismatch.match"], in: mismatch)
        try driver.capture("source-format-mismatch", target: mismatch)
        try await driver.click("project.mismatch.keep", in: mismatch)
        try await claims.wait("nativeLinkedAudioAndLinkUndo", "native linked source insertion", driver: driver) { editor.timeline.tracks.flatMap(\.clips).count == 2 }
        let inserted = editor.timeline
        guard let videoTrack = inserted.tracks.first(where: { $0.type == .video }), let video = videoTrack.clips.first,
              let audioTrack = inserted.tracks.first(where: { $0.type == .audio }), let audio = audioTrack.clips.first,
              video.mediaRef == a.id, audio.mediaRef == a.id, video.linkGroupId != nil, video.linkGroupId == audio.linkGroupId,
              video.startFrame == 0, video.durationFrames == 4 * fps, video.trimStartFrame == fps,
              audio.startFrame == video.startFrame, audio.durationFrames == video.durationFrames,
              audio.trimStartFrame == video.trimStartFrame, editor.timeline.width == 720, editor.timeline.height == 1280 else {
            throw GateBlocked("Native Insert did not preserve portrait settings, exact source range and linked audio.")
        }
        claims.note("mismatchKeptPortrait", inserted.width == 720 && inserted.height == 1280)
        claims.note("nativeLinkedAudioAndLinkUndo", video.linkGroupId != nil && video.linkGroupId == audio.linkGroupId)
        let typography = try await textAndTimelineClipboard(asset: a, clip: video, editor: editor, window: window, driver: driver)
        claims.note("textAndTimelineClipboard", typography.clipboard)
        let tracks = try await trackControls(videoTrack: videoTrack.id, audioTrack: audioTrack.id, editor: editor, window: window, driver: driver)
        try await GenericNLEAcceptance.pointerOnClip(video, editor: editor, window: window, driver: driver)
        try await claims.wait("nativeLinkedAudioAndLinkUndo", "actual linked clip selection", driver: driver) { editor.selectedClipIds == [video.id, audio.id] }
        try await clipMenu("Unlink", clip: video, editor: editor, window: window, driver: driver)
        try await claims.wait("nativeLinkedAudioAndLinkUndo", "native unlink", driver: driver) { editor.timeline.tracks.flatMap(\.clips).allSatisfy { $0.linkGroupId == nil } }
        let unlinked = editor.timeline
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await claims.wait("nativeLinkedAudioAndLinkUndo", "unlink Undo restores exact pair", driver: driver) { editor.timeline == inserted }
        try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
        try await claims.wait("nativeLinkedAudioAndLinkUndo", "unlink Redo", driver: driver) { editor.timeline == unlinked }
        try driver.pressKey(0, characters: "a", modifiers: .command, in: window)
        try await claims.wait("nativeLinkedAudioAndLinkUndo", "native select all clips", driver: driver) { editor.selectedClipIds == [video.id, audio.id] }
        try await clipMenu("Link", clip: video, editor: editor, window: window, driver: driver)
        try await claims.wait("nativeLinkedAudioAndLinkUndo", "native Link creates actual pair", driver: driver) {
            let clips = editor.timeline.tracks.flatMap(\.clips)
            return clips.count == 2 && clips[0].linkGroupId != nil && clips[0].linkGroupId == clips[1].linkGroupId
        }
        let relinked = editor.timeline
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await claims.wait("nativeLinkedAudioAndLinkUndo", "Link Undo", driver: driver) { editor.timeline == unlinked }
        try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
        try await claims.wait("nativeLinkedAudioAndLinkUndo", "Link Redo", driver: driver) { editor.timeline == relinked }
        try await GenericNLEAcceptance.pointerOnClip(video, editor: editor, window: window, driver: driver)
        try await claims.wait("nativeLinkedAudioAndLinkUndo", "select pair for independent overwrite", driver: driver) { editor.selectedClipIds == [video.id, audio.id] }
        try await clipMenu("Unlink", clip: video, editor: editor, window: window, driver: driver)
        try await claims.wait("nativeLinkedAudioAndLinkUndo", "explicitly preserve independent source audio", driver: driver) { editor.timeline.tracks.flatMap(\.clips).allSatisfy { $0.linkGroupId == nil } }
        let independentAudio = editor.timeline
        try await GenericNLEAcceptance.pointerOnRuler(frame: 2 * fps, window: window, driver: driver)
        try await claims.wait("nativeRangeInsertOverwrite", "native overwrite position", driver: driver) { editor.currentFrame == 2 * fps }
        try await driver.click("media.asset." + b.id, in: window)
        guard let index = editor.timeline.tracks.firstIndex(where: { $0.id == videoTrack.id }) else { throw GateBlocked("The native target track disappeared.") }
        try await driver.picker("source.target." + b.id, title: editor.timelineTrackDisplayLabel(at: index), expected: videoTrack.id, in: window)
        try await driver.click("source.overwrite." + b.id, in: window)
        try await claims.wait("nativeRangeInsertOverwrite", "native range overwrite", driver: driver) { editor.timeline.tracks.first(where: { $0.id == videoTrack.id })?.clips.count == 3 }
        let overwritten = editor.timeline
        let cuts = overwritten.tracks.first(where: { $0.id == videoTrack.id })!.clips.sorted { $0.startFrame < $1.startFrame }
        guard cuts.map(\.startFrame) == [0, 2 * fps, 3 * fps], cuts.map(\.durationFrames) == [2 * fps, fps, fps],
              cuts.map(\.mediaRef) == [a.id, b.id, a.id], cuts[1].trimStartFrame == 2 * fps,
              overwritten.totalFrames == 4 * fps,
              overwritten.tracks.first(where: { $0.id == audioTrack.id }) == independentAudio.tracks.first(where: { $0.id == audioTrack.id }) else {
            throw GateBlocked("Overwrite shifted later content or changed the unrelated original audio track.")
        }
        claims.note("nativeRangeInsertOverwrite", overwritten.totalFrames == 4 * fps && cuts.map(\.mediaRef) == [a.id, b.id, a.id])
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await claims.wait("nativeRangeInsertOverwrite", "Overwrite Undo exact timeline", driver: driver) { editor.timeline == independentAudio }
        try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
        try await claims.wait("nativeRangeInsertOverwrite", "Overwrite Redo exact timeline", driver: driver) { editor.timeline == overwritten }
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await claims.wait("nativeRangeInsertOverwrite", "restore for Insert comparison", driver: driver) { editor.timeline == independentAudio }
        try await driver.click("source.insert." + b.id, in: window)
        try await claims.wait("nativeRangeInsertOverwrite", "native insert extends film", driver: driver) { editor.timeline.totalFrames == 5 * fps }
        let ripple = editor.timeline
        let insertedCuts = ripple.tracks.first(where: { $0.id == videoTrack.id })!.clips.sorted { $0.startFrame < $1.startFrame }
        guard insertedCuts.map(\.startFrame) == [0, 2 * fps, 3 * fps], insertedCuts.map(\.durationFrames) == [2 * fps, fps, 2 * fps],
              insertedCuts.map(\.mediaRef) == [a.id, b.id, a.id], insertedCuts[1].trimStartFrame == 2 * fps else {
            throw GateBlocked("Insert did not preserve the displaced source tail and exact chosen range.")
        }
        claims.note("nativeRangeInsertOverwrite", ripple.totalFrames == 5 * fps && insertedCuts.map(\.mediaRef) == [a.id, b.id, a.id])
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await claims.wait("nativeRangeInsertOverwrite", "Insert Undo", driver: driver) { editor.timeline == independentAudio }
        try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
        try await claims.wait("nativeRangeInsertOverwrite", "Insert Redo", driver: driver) { editor.timeline == ripple }
        try driver.capture("insert-overwrite-linking", target: window)
        try await driver.click("media.asset." + b.id, in: window)
        try await driver.contextMenu("preview.history", path: ["Close Source"], in: window)
        try await claims.wait("sourceCloseAndClear", "native source close", driver: driver) { !editor.previewTabs.contains(where: { $0.id == PreviewTab.mediaAssetTabId(for: b.id) }) }
        try await driver.click("media.asset." + b.id, in: window)
        try await claims.wait("sourceCloseAndClear", "source close preserves remembered In/Out", driver: driver) { editor.sourceFrameRange(for: b) == (2 * fps)..<(3 * fps) }
        try await driver.click("source.clear." + b.id, in: window)
        try await claims.wait("sourceCloseAndClear", "native clear source range", driver: driver) { editor.sourceFrameRange(for: b) == 0..<(8 * fps) }
        try await driver.contextMenu("preview.history", path: ["Clear Source History"], in: window)
        try await claims.wait("sourceCloseAndClear", "native clear history leaves timeline unchanged", driver: driver) { editor.previewTabs == [.timeline] && editor.timeline == ripple }
        return ["sourceIDs": [a.id, b.id], "capture": captured, "typography": typography.fields, "sourceMemoryAndHistory": claims["sourceMemoryAndHistory"],
            "nativeRangeInsertOverwrite": claims["nativeRangeInsertOverwrite"], "nativeLinkedAudioAndLinkUndo": claims["nativeLinkedAudioAndLinkUndo"],
            "nativeTrackControls": tracks.controls, "nativeTrackHeight": tracks.height,
            "sourceCloseAndClear": claims["sourceCloseAndClear"], "textAndTimelineClipboard": claims["textAndTimelineClipboard"],
            "mismatchKeptPortrait": claims["mismatchKeptPortrait"], "fps": fps,
            "insertFrames": ripple.totalFrames, "overwriteFrames": overwritten.totalFrames,
            "timelineSHA256": try ExportArtwork.timelineHash(editor.timeline)]
    }

    static func workspace(_ focus: EditorViewModel.WorkspaceFocus, editor: EditorViewModel,
                          window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        try await driver.click("editor.workspace." + focus.rawValue, in: window, enabled: false)
        try await driver.wait("actual workspace " + focus.rawValue) {
            editor.workspaceFocus == focus && driver.state("editor.workspace." + focus.rawValue, in: window) == true
        }
    }

    static func sourceSeek(_ frame: Int, editor: EditorViewModel, window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        let duration = editor.activePreviewDurationFrames
        guard duration > frame, frame >= 0, editor.activePreviewTab != .timeline else { throw GateBlocked("The exact source seek is outside the selected source.") }
        try await driver.click("preview.scrubber", in: window, fraction: .init(x: (Double(frame) + 0.5) / Double(duration), y: 0.5))
        try await driver.wait("actual source frame \(frame)") { editor.sourcePlayheadFrame == frame }
    }

    private static func textAndTimelineClipboard(asset: MediaAsset, clip: Clip, editor: EditorViewModel,
                                                  window: NSWindow, driver: ProductionVisualSourcesDriver) async throws -> (fields: [String: Any], clipboard: Bool) {
        let before = editor.timeline, originalName = asset.libraryDisplayName
        let claims = AcceptanceClaims()
        try await driver.contextMenu("media.asset." + asset.id, path: ["Rename"], in: window)
        try await driver.clickField("media.rename." + asset.id, in: window)
        var typography: [String: Any] = [:]
        try await driver.wait("actual rename field owns keyboard and uses interface scale") {
            guard let field = window.firstResponder as? NSTextView, field.isEditable, field.string == originalName,
                  let root = window.contentView,
                  let frame = WorkspaceUIAcceptance.probeFrame(identifier: "media.rename." + asset.id, in: window) else { return false }
            let owners = AppNativeMenuAcceptance.views(root).compactMap { $0 as? NSTextField }.filter {
                let bounds = $0.convert($0.bounds, to: root)
                return $0.isEditable && !$0.isHiddenOrHasHiddenAncestor && $0.currentEditor() === field
                    && frame.insetBy(dx: -1, dy: -1).contains(bounds) && bounds.contains(NSPoint(x: frame.midX, y: frame.midY))
            }
            guard owners.count == 1, let ownerFont = owners[0].font, let editorFont = field.font else { return false }
            let scale = AppTheme.Typography.validatedScale(UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey))
            typography = ["id": "media.rename." + asset.id, "effectiveScale": scale,
                "ownerFontPointSize": ownerFont.pointSize, "editorFontPointSize": editorFont.pointSize,
                "ownsEditor": owners[0].currentEditor() === field && window.firstResponder === field, "viewport": [root.bounds.width, root.bounds.height], "backingScale": window.backingScaleFactor]
            return abs(ownerFont.pointSize - AppTheme.Typography.ui * scale) < 0.5
                && abs(editorFont.pointSize - AppTheme.Typography.ui * scale) < 0.5
        }
        try driver.record("native-interface-typography", fields: typography)
        try driver.pressKey(0, characters: "a", modifiers: .command, in: window)
        try driver.pressKey(8, characters: "c", modifiers: .command, in: window)
        try driver.pressKey(7, characters: "x", modifiers: .command, in: window)
        try await claims.wait("textUndoIsolated", "native text Cut", driver: driver) { driver.text("media.rename." + asset.id, in: window) == "" && editor.timeline == before }
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await claims.wait("textUndoIsolated", "field Undo leaves timeline intact", driver: driver) { driver.text("media.rename." + asset.id, in: window) == originalName && editor.timeline == before }
        try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
        try await claims.wait("textUndoIsolated", "field Redo leaves timeline intact", driver: driver) { driver.text("media.rename." + asset.id, in: window) == "" && editor.timeline == before }
        try driver.pressKey(9, characters: "v", modifiers: .command, in: window)
        try await claims.wait("textUndoIsolated", "native text Paste", driver: driver) { driver.text("media.rename." + asset.id, in: window) == originalName }
        try await GenericNLEAcceptance.pointerOnClip(clip, editor: editor, window: window, driver: driver)
        try await GenericNLEAcceptance.pointerOnRuler(frame: 0, window: window, driver: driver)
        try await driver.wait("actual linked timeline selection") { editor.selectedClipIds.count == 2 && editor.currentFrame == 0 && asset.libraryDisplayName == originalName }
        try driver.pressKey(7, characters: "x", modifiers: .command, in: window)
        try await claims.wait("cutUndoRedo", "native timeline Cut", driver: driver) { editor.timeline.tracks.flatMap(\.clips).isEmpty }
        let cut = editor.timeline
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await claims.wait("cutUndoRedo", "timeline Cut Undo", driver: driver) { editor.timeline == before }
        try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
        try await claims.wait("cutUndoRedo", "timeline Cut Redo", driver: driver) { editor.timeline == cut }
        try driver.pressKey(9, characters: "v", modifiers: .command, in: window)
        try await claims.wait("pastePreservedSourceAndLink", "native timeline Paste", driver: driver) { editor.timeline.tracks.flatMap(\.clips).count == 2 }
        let pasted = editor.timeline.tracks.flatMap(\.clips), oldIDs = Set(before.tracks.flatMap(\.clips).map(\.id))
        guard pasted.allSatisfy({ !oldIDs.contains($0.id) && $0.mediaRef == asset.id && $0.durationFrames == clip.durationFrames
            && $0.trimStartFrame == clip.trimStartFrame }), pasted[0].linkGroupId != nil,
              pasted[0].linkGroupId == pasted[1].linkGroupId else { throw GateBlocked("Clipboard Paste lost source range, identity or linked audio.") }
        claims.note("pastePreservedSourceAndLink", pasted.count == 2 && pasted[0].linkGroupId == pasted[1].linkGroupId)
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await claims.wait("pastePreservedSourceAndLink", "timeline Paste Undo", driver: driver) { editor.timeline == cut }
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await claims.wait("pastePreservedSourceAndLink", "restore cut original instances", driver: driver) { editor.timeline == before }
        let keys = ["textUndoIsolated", "cutUndoRedo", "pastePreservedSourceAndLink"]
        try driver.record("text-versus-timeline-clipboard", fields: Dictionary(uniqueKeysWithValues: keys.map { ($0, claims[$0]) }))
        return (typography, keys.allSatisfy { claims[$0] })
    }

    private static func trackControls(videoTrack: String, audioTrack: String, editor: EditorViewModel,
                                      window: NSWindow, driver: ProductionVisualSourcesDriver) async throws -> (controls: Bool, height: Bool) {
        let claims = AcceptanceClaims()
        guard let root = window.contentView,
              let header = AppNativeMenuAcceptance.views(root).compactMap({ $0 as? TimelineHeaderView }).first(where: { !$0.isHiddenOrHasHiddenAncestor }) else {
            throw GateBlocked("The real track header is unavailable.")
        }
        for (trackID, kind) in [(videoTrack, "hidden"), (audioTrack, "muted"), (audioTrack, "syncLocked")] {
            let before = editor.timeline
            guard let index = before.tracks.firstIndex(where: { $0.id == trackID }) else { throw GateBlocked("The target track is missing.") }
            try await LayeredTimelineOwnerAcceptance.revealTrack(trackID, editor: editor, window: window, driver: driver)
            header.displayIfNeeded()
            let rect = kind == "hidden" ? header.hideButtonRects[index] : kind == "muted" ? header.muteButtonRects[index] : header.syncLockButtonRects[index]
            guard let rect, header.visibleRect.contains(rect) else { throw GateBlocked("The actual track control is clipped: " + kind) }
            try AppNativeMenuAcceptance.pointer(NSPoint(x: rect.midX, y: rect.midY), in: header, window: window, driver: driver, label: "track." + kind)
            try await claims.wait(kind, "native track " + kind, driver: driver) {
                guard let changed = editor.timeline.tracks.first(where: { $0.id == trackID }) else { return false }
                return kind == "hidden" ? changed.hidden != before.tracks[index].hidden
                    : kind == "muted" ? changed.muted != before.tracks[index].muted : changed.syncLocked != before.tracks[index].syncLocked
            }
            let after = editor.timeline
            claims.note(kind, after.tracks.map(\.clips) == before.tracks.map(\.clips))
            guard claims[kind] else { throw GateBlocked("A track toggle modified media instances.") }
            try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
            try await claims.wait("exactUndoRedo", "track toggle Undo", driver: driver) { editor.timeline == before }
            try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
            try await claims.wait("exactUndoRedo", "track toggle Redo", driver: driver) { editor.timeline == after }
            try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
            try await claims.wait("exactUndoRedo", "restore track control", driver: driver) { editor.timeline == before }
        }
        let before = editor.timeline
        guard let index = before.tracks.firstIndex(where: { $0.id == videoTrack }) else { throw GateBlocked("The resize track disappeared.") }
        try await LayeredTimelineOwnerAcceptance.revealTrack(videoTrack, editor: editor, window: window, driver: driver)
        let geometry = TimelineGeometry(editor: editor, bounds: header.bounds)
        let point = NSPoint(x: header.bounds.midX, y: geometry.trackY(at: index) + geometry.trackHeight(at: index))
        try await AppNativeMenuAcceptance.drag(from: point, to: .init(x: point.x, y: point.y + 24), in: header,
            window: window, driver: driver, label: "track.height")
        try await claims.wait("height", "actual track height drag", driver: driver) { editor.timeline.tracks[index].displayHeight > before.tracks[index].displayHeight + 20 }
        let resized = editor.timeline
        claims.note("height", resized.tracks.map(\.clips) == before.tracks.map(\.clips))
        guard claims["height"] else { throw GateBlocked("Track resizing changed clip content.") }
        try driver.capture("track-resized", target: window)
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await claims.wait("height", "track height Undo", driver: driver) { editor.timeline == before }
        try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
        try await claims.wait("height", "track height Redo", driver: driver) { editor.timeline == resized }
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await claims.wait("height", "track height restored", driver: driver) { editor.timeline == before }
        try driver.record("native-track-controls", fields: ["visibility": claims["hidden"], "mute": claims["muted"], "syncLock": claims["syncLocked"],
            "heightBefore": before.tracks[index].displayHeight, "heightAfter": resized.tracks[index].displayHeight, "exactUndoRedo": claims["exactUndoRedo"]])
        return (["hidden", "muted", "syncLocked", "exactUndoRedo"].allSatisfy { claims[$0] }, claims["height"])
    }

    private static func clipMenu(_ title: String, clip: Clip, editor: EditorViewModel,
                                  window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        guard let root = window.contentView,
              let view = AppNativeMenuAcceptance.views(root).compactMap({ $0 as? TimelineView }).first(where: { !$0.isHiddenOrHasHiddenAncestor }),
              let index = editor.timeline.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clip.id }) }) else {
            throw GateBlocked("The actual clip context-menu target is unavailable.")
        }
        let rect = view.geometry.clipRect(for: clip, trackIndex: index)
        try await NativeOwnerContextMenu.choose(title, window: window, driver: driver) {
            try AppNativeMenuAcceptance.pointer(.init(x: rect.midX, y: rect.midY), in: view,
                window: window, driver: driver, label: "clip." + title, right: true)
        }
    }

    private static func captureSource(_ asset: MediaAsset, frame: Int, editor: EditorViewModel,
                                       window: NSWindow, directory: URL, driver: ProductionVisualSourcesDriver) async throws -> [String: Any] {
        let original = Set(editor.mediaAssets.map(\.id)), timeline = editor.timeline
        try await driver.click("preview.capture-frame", in: window)
        try await driver.wait("native exact frame capture", seconds: 30) { editor.mediaAssets.contains { !original.contains($0.id) && $0.type == .image } }
        guard let image = editor.mediaAssets.first(where: { !original.contains($0.id) }), editor.timeline == timeline else {
            throw GateBlocked("Capture Frame did not create a separate media identity.")
        }
        let source = asset.url, output = image.url, fps = editor.timeline.fps
        let pixels = try await Task.detached {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
            let expected = try await generator.image(at: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
            guard CMTimeCompare(expected.actualTime, CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))) == 0,
                  let data = CGImageSourceCreateWithURL(output as CFURL, nil), let actual = CGImageSourceCreateImageAtIndex(data, 0, nil),
                  actual.width == expected.image.width, actual.height == expected.image.height else {
                throw GateBlocked("Captured frame dimensions or exact presentation time differ from the selected source.")
            }
            let left = try pixelHash(expected.image), right = try pixelHash(actual)
            guard left == right else { throw GateBlocked("Captured frame pixels differ from the displayed source frame.") }
            return right
        }.value
        let destination = directory.appendingPathComponent("captured-source.png")
        try FileManager.default.copyItem(at: output, to: destination)
        try driver.record("source-frame-capture", fields: ["frame": frame, "fps": fps, "sourceID": asset.id,
            "newAssetID": image.id, "pixelsSHA256": pixels, "file": destination.lastPathComponent])
        return ["frame": frame, "fps": fps, "sourceID": asset.id, "newAssetID": image.id,
            "pixelsSHA256": pixels, "file": destination.lastPathComponent, "fileSHA256": try FileDigest.sha256(of: destination)]
    }

    private nonisolated static func pixelHash(_ image: CGImage) throws -> String {
        var pixels = Data(count: image.width * image.height * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)); return true
        }
        guard rendered else { throw GateBlocked("The independent frame pixel comparison could not render.") }
        return SHA256.hash(data: pixels).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
enum NativeOwnerContextMenu {
    static func choose(_ title: String, window: NSWindow, driver: ProductionVisualSourcesDriver,
                       open: () throws -> Void) async throws {
        let navigator = NativeMenuKeyboardPath(path: [.title(title)], level: { menu in
            menu.items.filter { !$0.isHidden && !$0.isSeparatorItem && $0.isEnabled }.map(\.title)
        }, press: { code, characters in try driver.pressKey(code, characters: characters, in: window) })
        defer { navigator.close() }
        try open()
        do {
            try await driver.wait("actual clip menu " + title) { navigator.done }
        } catch { navigator.root?.cancelTracking(); throw error }
        _ = try navigator.requireChoice()
        let fields: [String: Any] = ["item": title, "titles": navigator.menus.first ?? [], "closed": navigator.closed]
        try driver.record("native-clip-menu", fields: fields.merging(navigator.evidence) { current, _ in current })
    }
}

@MainActor
final class NativeOwnerMenuObserver: NSObject {
    private let handle: @MainActor (NSMenu) -> Void

    init(name: Notification.Name, handle: @escaping @MainActor (NSMenu) -> Void) {
        self.handle = handle
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(receive(_:)), name: name, object: nil)
    }

    @objc private func receive(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu else { return }
        handle(menu)
    }
}

// Each arrow key follows the menu's own highlight, so neither Home nor where the menu opened decides the chosen item.
@MainActor
final class NativeMenuKeyboardPath {
    enum Choice {
        case title(String)
        case enabledIndex(Int)
    }

    private let path: [Choice]
    private let accepts: @MainActor (NSMenu) -> Bool
    private let level: @MainActor (NSMenu) -> [String]
    private let press: @MainActor (UInt16, String) throws -> Void
    private var observers: [NativeOwnerMenuObserver] = []
    private let actions: MenuActionObserver
    private var timer: Timer?
    private var current: NSMenu?
    private var target: NSMenuItem?
    private var pending: (key: String, from: NSMenuItem?, at: TimeInterval)?
    private var releasedAt: TimeInterval?
    private var moves = 0
    private var depth = -1
    private var submenuBegan = false
    private(set) var root: NSMenu?
    private(set) var menus: [[String]] = []
    private(set) var keys: [[String: Any]] = []
    private(set) var chosen: NSMenuItem?
    private(set) var closed = false
    private(set) var error: String?

    var done: Bool { closed || error != nil }
    var sentItems: [String] { actions.items.map(\.title) }
    var sentChosenItem: Bool { chosen.map { item in actions.items.contains { $0 === item } } ?? false }

    init(path: [Choice], accepts: @escaping @MainActor (NSMenu) -> Bool = { _ in true },
         level: @escaping @MainActor (NSMenu) -> [String] = { $0.items.map(\.title) },
         press: @escaping @MainActor (UInt16, String) throws -> Void) {
        self.path = path
        self.accepts = accepts
        self.level = level
        self.press = press
        actions = MenuActionObserver()
        observers = [
            NativeOwnerMenuObserver(name: NSMenu.didBeginTrackingNotification) { [weak self] menu in self?.begin(menu) },
            NativeOwnerMenuObserver(name: NSMenu.didEndTrackingNotification) { [weak self] menu in
                guard let self, menu === self.root else { return }
                self.closed = true
                self.stopTimer()
            }]
    }

    func close() {
        stopTimer()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        actions.close()
    }

    func requireChoice() throws -> NSMenuItem {
        if let error { throw GateBlocked(error) }
        guard let chosen, menus.count == path.count else {
            throw GateBlocked("The native menu closed before its keyboard choice: \(menus.last ?? [])")
        }
        guard actions.items.isEmpty || sentChosenItem else {
            throw GateBlocked("The native menu sent \(sentItems) instead of " + chosen.title + ".")
        }
        return chosen
    }

    var evidence: [String: Any] {
        ["keys": keys, "chosen": chosen?.title as Any? ?? NSNull(), "sentItems": sentItems, "sentChosenItem": sentChosenItem,
         "navigationError": error as Any? ?? NSNull()]
    }

    private func begin(_ menu: NSMenu) {
        if root != nil, depth > 0, menu === current { submenuBegan = true }
        guard root == nil, !path.isEmpty, accepts(menu) else { return }
        root = menu
        enter(menu)
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func enter(_ menu: NSMenu) {
        current = menu
        target = nil
        moves = 0
        depth += 1
        submenuBegan = false
    }

    // SwiftUI may fill or rebuild a menu's items once it opens, so the target is resolved from what the open menu holds.
    private func resolve(_ menu: NSMenu) {
        let titles = level(menu)
        if depth < menus.count { menus[depth] = titles } else { menus.append(titles) }
        let enabled = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden && $0.isEnabled }
        switch path[depth] {
        case .title(let title):
            target = enabled.first { $0.title == title }
            if target == nil { fail("The native menu does not contain an enabled item: " + title) }
        case .enabledIndex(let index):
            target = enabled.indices.contains(index) ? enabled[index] : nil
            if target == nil { fail("The native menu has no enabled item at position \(index).") }
        }
    }

    private func step() {
        guard let menu = current, chosen == nil, error == nil, !closed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A pointer-opened menu takes keys only after that click's Up, as a user's click leaves it open.
        if CGEventSource.buttonState(.combinedSessionState, button: .left) { releasedAt = nil; return }
        guard let released = releasedAt else { releasedAt = now; return }
        guard now - released >= 0.1 else { return }
        let highlighted = menu.highlightedItem
        if let pending {
            // A keyboard-opened submenu answers Right by tracking or by highlighting its first item.
            let answered = pending.key == "Right" ? submenuBegan || highlighted != nil : highlighted !== pending.from
            if !answered {
                if now - pending.at < 2 { return }
                // A resent key could still trail Return, so an unanswered key ends the choice instead.
                fail("The native menu did not answer " + pending.key + " (highlighted: " + (highlighted?.title ?? "none") + ").")
                return
            }
            self.pending = nil
        }
        if target.map({ item in !menu.items.contains { $0 === item } }) ?? true { resolve(menu) }
        guard let target, error == nil else { return }
        if highlighted === target {
            if depth + 1 < path.count {
                guard let submenu = target.submenu else { fail("The native menu has no submenu: " + target.title); return }
                send(124, "\u{f703}", "Right", from: highlighted)
                guard error == nil else { return }
                enter(submenu)
                pending = (key: "Right", from: nil, at: now)
            } else {
                send(36, "\r", "Return", from: highlighted)
                guard error == nil else { return }
                chosen = target
                stopTimer()
            }
            return
        }
        moves += 1
        guard moves <= 4 * menu.items.count + 8, let goal = menu.items.firstIndex(where: { $0 === target }) else {
            fail("The native menu highlight did not reach " + target.title + " (highlighted: " + (highlighted?.title ?? "none") + ").")
            return
        }
        let position = highlighted.flatMap { item in menu.items.firstIndex { $0 === item } }
        let down = position.map { $0 < goal } ?? true
        send(down ? 125 : 126, down ? "\u{f701}" : "\u{f700}", down ? "Down" : "Up", from: highlighted)
        pending = (key: down ? "Down" : "Up", from: highlighted, at: now)
    }

    private func send(_ code: UInt16, _ characters: String, _ name: String, from highlighted: NSMenuItem?) {
        keys.append(["key": name, "highlighted": highlighted?.title as Any? ?? NSNull(),
                     "uptime": ProcessInfo.processInfo.systemUptime])
        do { try press(code, characters) } catch { fail(error.localizedDescription) }
    }

    private func fail(_ message: String) {
        guard error == nil else { return }
        error = message
        stopTimer()
        root?.cancelTracking()
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
