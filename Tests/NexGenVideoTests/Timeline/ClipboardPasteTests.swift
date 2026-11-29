import Foundation
import Testing
@testable import NexGenVideo

@Suite("Clipboard paste after the source tracks were pruned")
@MainActor
struct ClipboardPasteTests {
    @Test func pasteAfterCuttingEveryClipRecreatesTheLinkedTracksInOneUndoStep() {
        var video = Fixtures.clip(id: "video", start: 0, duration: 60, trimStart: 12)
        var audio = Fixtures.clip(id: "audio", mediaType: .audio, start: 0, duration: 60, trimStart: 12)
        video.linkGroupId = "link"
        audio.linkGroupId = "link"
        let editor = EditorViewModel()
        editor.setWorkspaceFocus(.edit)
        editor.timeline = Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [video]), Fixtures.audioTrack(clips: [audio])])
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        editor.selectedClipIds = [video.id, audio.id]

        undo.beginUndoGrouping()
        editor.cutSelectedClipsToClipboard()
        undo.endUndoGrouping()
        #expect(editor.timeline.tracks.isEmpty)
        let cut = editor.timeline

        undo.beginUndoGrouping()
        editor.pasteClipsAtPlayhead()
        undo.endUndoGrouping()
        let tracks = editor.timeline.tracks
        #expect(tracks.map(\.type) == [.video, .audio])
        let pasted = tracks.flatMap(\.clips)
        #expect(pasted.count == 2)
        #expect(pasted.allSatisfy { $0.id != video.id && $0.id != audio.id && $0.trimStartFrame == 12 && $0.durationFrames == 60 })
        #expect(pasted.first?.linkGroupId != nil && pasted.first?.linkGroupId == pasted.last?.linkGroupId)
        #expect(editor.selectedClipIds == Set(pasted.map(\.id)))

        undo.undo()
        #expect(editor.timeline == cut)
    }

    @Test func pasteReturnsAnEntryToItsSurvivingSourceTrack() {
        var video = Fixtures.clip(id: "video", start: 0, duration: 60)
        var audio = Fixtures.clip(id: "audio", mediaType: .audio, start: 0, duration: 60)
        video.linkGroupId = "link"
        audio.linkGroupId = "link"
        let keep = Fixtures.clip(id: "keep", mediaType: .audio, start: 200, duration: 30)
        let audioTrack = Fixtures.audioTrack(id: "audio-track", clips: [audio, keep])
        let editor = EditorViewModel()
        editor.setWorkspaceFocus(.edit)
        editor.timeline = Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [video]), audioTrack])
        editor.selectedClipIds = [video.id, audio.id]

        editor.cutSelectedClipsToClipboard()
        #expect(editor.timeline.tracks.map(\.id) == [audioTrack.id])
        editor.pasteClipsAtPlayhead()

        let tracks = editor.timeline.tracks
        #expect(tracks.map(\.type) == [.video, .audio])
        #expect(tracks.last?.id == audioTrack.id)
        #expect(tracks.last?.clips.count == 2)
        #expect(tracks.first?.clips.count == 1)
    }
}
