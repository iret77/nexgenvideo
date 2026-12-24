import AppKit
import AVFoundation
import NexGenEngine

@MainActor
enum ProductionV2AudioAcceptance {
    struct Selection: Sendable {
        let path: String
        let sha256: String
        let mediaID: String
        let trackID: String
        let clip: Clip
    }

    /// The effect audio the owner imports: its project path, file and digest.
    struct Source: Sendable {
        let path: String
        let url: URL
        let sha256: String
    }

    /// The level the owner types for the inserted effect.
    static let volumeDB = -6.0

    static func writeSource(dataRoot root: URL) async throws -> Source {
        let path = "bible/refs/native-effect.wav"
        _ = try ProjectLocalFile.ensureDirectory("bible/refs", dataRoot: root)
        let url = root.appendingPathComponent(path)
        try writeAudioFixture(to: url)
        return Source(path: path, url: url, sha256: try await Task.detached { try FileDigest.sha256(of: url) }.value)
    }

    /// The marked source range in frames: from half a second to one and a half seconds of the two-second effect.
    static func sourceRange(fps: Int) -> (first: Int, end: Int, total: Int) { (fps / 2, fps * 3 / 2, fps * 2) }

    /// The imported effect, inserted at film frame zero with its marked range and typed level, through the editor calls
    /// the native import, Mark In and Out, Insert and the level field make.
    static func insert(context: ProductionPlanningAcceptanceFixture.Context) async throws -> Selection {
        let editor = context.editor
        let source = try await writeSource(dataRoot: context.dataRoot)
        let existing = Set(editor.mediaAssets.map(\.id))
        await MediaImportFlow.importItems([source.url], into: nil, editor: editor)
        let imported = editor.mediaAssets.filter { !existing.contains($0.id) }
        let importedURL = imported.first?.url
        guard imported.count == 1, let importedAsset = imported.first, importedAsset.type == .audio, let importedURL,
              try await Task.detached(operation: { try FileDigest.sha256(of: importedURL) }).value == source.sha256 else {
            throw GateBlocked("The effect import did not add exactly one audio source with the written bytes.")
        }
        editor.setWorkspaceFocus(.edit)
        editor.seekToFrame(0)
        editor.selectMediaAsset(importedAsset)
        // The import reads the effect's duration after adding it; Insert becomes available once the source is placeable,
        // which the native driver waits for on the Insert control.
        func current() -> MediaAsset? { editor.mediaAssets.first { $0.id == importedAsset.id } }
        guard await WorkspaceUIAcceptance.waitUntil(timeout: .seconds(30), {
            current().map { editor.sourceEditUnavailableReason(for: $0) == nil } == true
        }), let asset = current() else {
            throw GateBlocked("The imported effect did not become placeable: "
                + (current().flatMap { editor.sourceEditUnavailableReason(for: $0) } ?? "it left the library") + ".")
        }
        let range = sourceRange(fps: editor.timeline.fps)
        // The source playhead at each frame, then Mark In and Mark Out, as the scrubber clicks and buttons do.
        editor.seekSourceToFrame(range.first)
        editor.markSourceIn(asset)
        editor.seekSourceToFrame(range.end)
        editor.markSourceOut(asset)
        guard editor.sourceFrameRange(for: asset) == range.first..<range.end else {
            throw GateBlocked("Mark In and Mark Out did not set the effect's source range.")
        }
        let before = Set(editor.timeline.tracks.flatMap(\.clips).map(\.id))
        if let reason = editor.sourceEditUnavailableReason(for: asset) { throw GateBlocked("The effect cannot be inserted: \(reason)") }
        guard editor.editSource(asset, operation: .insert),
              let track = editor.timeline.tracks.first(where: { $0.type == .audio && $0.clips.contains { !before.contains($0.id) && $0.mediaRef == asset.id } }),
              let clip = track.clips.first(where: { !before.contains($0.id) && $0.mediaRef == asset.id }),
              clip.startFrame == 0, clip.trimStartFrame == range.first, clip.durationFrames == range.end - range.first else {
            throw GateBlocked("The effect insert differs from the marked source range or film position.")
        }
        editor.commitVolume(clipId: clip.id, valueDb: volumeDB)
        guard let final = editor.timeline.tracks.flatMap(\.clips).first(where: { $0.id == clip.id }),
              abs(final.volume - pow(10.0, volumeDB / 20.0)) < 0.000001 else {
            throw GateBlocked("The effect level was not committed.")
        }
        editor.setWorkspaceFocus(.production)
        return .init(path: source.path, sha256: source.sha256, mediaID: asset.id, trackID: track.id, clip: final)
    }

    static func insert(context: ProductionPlanningAcceptanceFixture.Context,
                       driver: ProductionVisualSourcesDriver) async throws -> Selection {
        let editor = context.editor, window = driver.window
        let source = try await writeSource(dataRoot: context.dataRoot)
        let path = source.path, url = source.url, hash = source.sha256
        let existing = Set(editor.mediaAssets.map(\.id))
        try await driver.click("editor.workspace.media", in: window, enabled: false)
        try await driver.wait("audio import workspace") { editor.workspaceFocus == .media }
        try await driver.chooseFile(url, in: window, trigger: "media.action.Import")
        try await driver.wait("actual effect audio imported", seconds: 30) {
            editor.mediaAssets.contains { !existing.contains($0.id) && $0.type == .audio && $0.userFacingFilename == url.lastPathComponent }
        }
        let imported = editor.mediaAssets.filter { !existing.contains($0.id) }
        let importedURL = imported.first?.url
        guard imported.count == 1, let asset = imported.first, let importedURL,
              try await Task.detached(operation: { try FileDigest.sha256(of: importedURL) }).value == hash else {
            throw GateBlocked("Native effect import did not preserve exactly one actual audio source.")
        }
        try await GenericNLEAcceptance.workspace(.edit, editor: editor, window: window, driver: driver)
        try await GenericNLEAcceptance.settledTimeline(in: window, driver: driver)
        for _ in 0..<8 where editor.activePreviewTab != .timeline {
            let shown = editor.activePreviewTabId
            try await driver.contextMenu("preview.history", path: [editor.canGoBackPreviewTab ? "Previous Preview" : "Close Source"], in: window)
            try await driver.wait("preview history leaves " + shown) { editor.activePreviewTabId != shown }
        }
        guard editor.activePreviewTab == .timeline else { throw GateBlocked("The Film Preview could not be selected from the preview history.") }
        try await driver.click("preview.transport.backward.end.fill", in: window)
        try await driver.wait("additional audio starts at intended film frame") {
            editor.activePreviewTab == .timeline && editor.currentFrame == 0
        }
        try await revealTile(asset.id, editor: editor, driver: driver)
        try await driver.click("media.asset." + asset.id, in: window)
        try await driver.wait("actual audio source range controls") { driver.state("source.insert." + asset.id, in: window) == true }
        let (first, end, total) = sourceRange(fps: editor.timeline.fps)
        for (frame, mark) in [(first, "in"), (end, "out")] {
            try await driver.click("preview.scrubber", in: window,
                fraction: .init(x: (Double(frame) + 0.5) / Double(total), y: 0.5))
            try await driver.wait("native source frame \(frame)") { driver.text("preview.timecode", in: window) == String(frame) }
            try await driver.click("source." + mark + "." + asset.id, in: window)
            try await driver.wait("native source " + mark) { driver.text("source." + mark + "." + asset.id, in: window) == String(frame) }
        }
        let before = Set(editor.timeline.tracks.flatMap(\.clips).map(\.id))
        try await driver.click("source.insert." + asset.id, in: window)
        try await driver.wait("additional native audio inserted") {
            editor.timeline.tracks.flatMap(\.clips).contains { !before.contains($0.id) && $0.mediaRef == asset.id }
        }
        guard let track = editor.timeline.tracks.first(where: { $0.type == .audio && $0.clips.contains { !before.contains($0.id) && $0.mediaRef == asset.id } }),
              let clip = track.clips.first(where: { !before.contains($0.id) && $0.mediaRef == asset.id }),
              clip.startFrame == 0, clip.trimStartFrame == first, clip.durationFrames == end - first else {
            throw GateBlocked("The native audio insert differs from the marked source range or timeline position.")
        }
        try await GenericNLEAcceptance.pointerOnClip(clip, editor: editor, window: window, driver: driver)
        try await driver.wait("actual audio clip selected") { editor.selectedClipIds == [clip.id] }
        try await driver.click("editor.workspace.postproduction", in: window, enabled: false)
        try await driver.wait("native audio level editor") { editor.workspaceFocus == .postproduction }
        // Each workspace keeps its own selection, so the clip is chosen again on the Postproduction timeline.
        try await GenericNLEAcceptance.settledTimeline(in: window, driver: driver)
        try await GenericNLEAcceptance.pointerOnClip(clip, editor: editor, window: window, driver: driver)
        try await driver.wait("audio clip inspected in Postproduction") {
            editor.selectedClipIds == [clip.id] && editor.inspectedObject == .clip(clip.id)
        }
        try await driver.fill("editing.audio.volume", value: String(format: "%.1f", volumeDB), in: window, requireFocusExit: true)
        let expectedVolume = pow(10.0, volumeDB / 20.0)
        try await driver.wait("typed audio level committed") {
            guard let value = editor.timeline.tracks.flatMap(\.clips).first(where: { $0.id == clip.id }) else { return false }
            return abs(value.volume - expectedVolume) < 0.000001
        }
        guard let final = editor.timeline.tracks.flatMap(\.clips).first(where: { $0.id == clip.id }),
              final.startFrame == clip.startFrame, final.trimStartFrame == clip.trimStartFrame,
              final.durationFrames == clip.durationFrames else { throw GateBlocked("The native level edit changed source timing.") }
        try driver.capture("additional-audio-native-range-and-level", target: window)
        try driver.record("native additional Music Video audio", fields: ["mediaID": asset.id, "trackID": track.id,
            "clipID": final.id, "sourceSHA256": hash, "firstFrame": first, "endFrame": end,
            "startFrame": final.startFrame, "volume": final.volume, "fps": editor.timeline.fps])
        try await driver.click("editor.workspace.production", in: window, enabled: false)
        try await driver.wait("return to approved audio planning") { editor.workspaceFocus == .production }
        return .init(path: path, sha256: hash, mediaID: asset.id, trackID: track.id, clip: final)
    }

    static func revealTile(_ assetID: String, editor: EditorViewModel, driver: ProductionVisualSourcesDriver) async throws {
        let id = "media.asset." + assetID, prefix = "media.asset.", window = driver.window
        func tiles() -> [AppRelaunchClickProbeView] {
            (window.contentView.map { AppNativeMenuAcceptance.views($0) } ?? []).compactMap { $0 as? AppRelaunchClickProbeView }
                .filter { $0.identifier?.rawValue.hasPrefix(prefix) == true && $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
        }
        func realized() -> Bool { tiles().contains { $0.identifier?.rawValue == id } }
        func failure(_ reason: String) -> GateBlocked {
            let ordered = editor.mediaPanelOrderedItemIds
            return GateBlocked("The media library did not realize the tile of asset " + assetID + " (" + reason + "): library position "
                + (ordered.firstIndex(of: assetID).map { String($0 + 1) } ?? "absent") + " of \(ordered.count), "
                + "\(editor.mediaPanelColumnCount) columns, realized tiles: "
                + tiles().compactMap { $0.identifier?.rawValue }.joined(separator: ", ") + ".")
        }
        var settle = Duration.seconds(10)
        for _ in 0..<60 {
            if await WorkspaceUIAcceptance.waitUntil(timeout: settle, { realized() }) {
                try await driver.reveal(id, in: window)
                return
            }
            settle = .seconds(1)
            let ordered = editor.mediaPanelOrderedItemIds
            guard let target = ordered.firstIndex(of: assetID) else { throw failure("absent from the library order") }
            guard let scroll = tiles().first?.enclosingScrollView, let root = window.contentView,
                  let screen = NSScreen.screens.first else { throw failure("no realized tile shows the media grid") }
            let clip = scroll.contentView, viewport = clip.visibleRect
            let visible = tiles().filter { $0.enclosingScrollView === scroll && $0.convert($0.bounds, to: clip).intersects(viewport) }
                .compactMap { $0.identifier?.rawValue.dropFirst(prefix.count) }.compactMap { ordered.firstIndex(of: String($0)) }.sorted()
            guard let first = visible.first, let last = visible.last, target < first || target > last else {
                throw failure("its visible neighbours did not realize it")
            }
            let wheelPoint = ([0.5, 0.25, 0.75] as [CGFloat]).lazy.map { NSPoint(x: viewport.midX, y: viewport.minY + viewport.height * $0) }.first { point in
                root.hitTest(clip.convert(point, to: root.superview)).map { ProductionVisualSourcesDriver.ownsWheelHit($0, scroll: scroll) } == true
            }
            guard let wheelPoint else { throw failure("the media grid exposes no point for wheel input") }
            let forward = target > last, before = clip.bounds.minY
            let amount = Int32(min(72, max(1, viewport.height / 6)))
            let screenPoint = window.convertPoint(toScreen: clip.convert(wheelPoint, to: nil))
            try await driver.postWheel(delta: forward ? -amount : amount,
                at: CGPoint(x: screenPoint.x, y: screen.frame.maxY - screenPoint.y), in: window)
            guard await WorkspaceUIAcceptance.waitUntil(timeout: .seconds(3), { clip.bounds.minY != before }) else {
                throw failure("wheel input no longer moves the media grid")
            }
            try driver.record("native media library scroll", fields: ["assetID": assetID, "forward": forward,
                "before": before, "after": clip.bounds.minY])
        }
        throw failure("native scrolling did not reach it")
    }

    static func bind(_ selection: Selection, in base: MusicvideoProductionPlanDraftV1,
                     context: ProductionPlanningAcceptanceFixture.Context) async throws -> MusicvideoProductionPlanDraftV1 {
        let root = context.dataRoot
        let assets = try await Task.detached { try PipelineShotPlanningPromotionStore.availableAssets(dataRoot: root) }.value
        guard let asset = assets.first(where: { $0.path == selection.path && $0.sha256 == selection.sha256 && $0.modality == .audio }) else {
            throw GateBlocked("The natively inserted audio is missing from the actual prepared planning graph.")
        }
        return .init(performanceSegments: base.performanceSegments,
            finalMix: .init(originalSongTimelineStartSeconds: base.finalMix.originalSongTimelineStartSeconds,
                originalSongOccurrences: base.finalMix.originalSongOccurrences, providerSongAudioMuted: base.finalMix.providerSongAudioMuted,
                approvedAdditionalLayerIDs: [asset.id], creditAndUsageNote: "Native acceptance's generated test tone."),
            visualArc: base.visualArc, coverage: base.coverage)
    }

    private static func writeAudioFixture(to url: URL) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000),
              let samples = buffer.floatChannelData?[0] else { throw GateBlocked("The audio source fixture could not be allocated.") }
        buffer.frameLength = 96_000
        for index in 0..<96_000 { samples[index] = Float(0.15 * sin(2 * .pi * 997 * Double(index) / 48_000)) }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }
}
