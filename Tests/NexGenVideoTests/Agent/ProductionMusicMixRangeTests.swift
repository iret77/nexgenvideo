import Foundation
import Testing
import NexGenEngine
@testable import NexGenVideo

@Suite("Music Video additional audio ranges")
struct ProductionMusicMixRangeTests {
    @Test("A declared audio layer retains its actual source clock and explicit NLE range")
    func exactNativeRange() throws {
        let source = CanonicalArtifactReferenceV1(id: "ambience", role: "musicvideo.additional-audio",
            path: "audio/ambience.wav", sha256: String(repeating: "0", count: 64))
        let layer = PipelineProductionMusicMix.Layer(assetID: source.id, trackID: "audio-track", clipID: "audio-clip",
            source: source, sourceStartValue: 48_000, sourceStartTimescale: 48_000,
            sourceEndValue: 480_001, sourceEndTimescale: 48_000, sourceTimescale: 48_000)
        var clip = Clip(id: layer.clipID, mediaRef: source.id, mediaType: .audio, sourceClipType: .audio,
            startFrame: 90, durationFrames: 270, trimStartFrame: 30)
        try PipelineProductionMusicMix.requireRange(clip, layer: layer, fps: 30)
        clip.trimStartFrame = 0
        #expect(throws: (any Error).self) { try PipelineProductionMusicMix.requireRange(clip, layer: layer, fps: 30) }
        clip.trimStartFrame = 30
        clip.durationFrames = 272
        #expect(throws: (any Error).self) { try PipelineProductionMusicMix.requireRange(clip, layer: layer, fps: 30) }
        clip.durationFrames = 270
        clip.speed = 2
        #expect(throws: (any Error).self) { try PipelineProductionMusicMix.requireRange(clip, layer: layer, fps: 30) }
    }
    @Test func actualLibraryCopyMustMatchApprovedBytes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("native-effect.wav")
        let library = root.appendingPathComponent("library-copy.wav")
        let bytes = Data("actual imported audio bytes".utf8)
        try bytes.write(to: source)
        try FileManager.default.copyItem(at: source, to: library)
        let expected = FileDigest.sha256(of: bytes)
        #expect(PipelineProductionMusicMix.matchesSource(library, sha256: expected))
        try Data("different audio bytes".utf8).write(to: library)
        #expect(!PipelineProductionMusicMix.matchesSource(library, sha256: expected))
        #expect(!PipelineProductionMusicMix.matchesSource(root, sha256: expected))
    }

    @Test func nativeStartupSongIsReplacedOnlyWhenItsActualSourceAndTrackAreExclusive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("song.wav")
        let bytes = Data("actual native song bytes".utf8)
        try bytes.write(to: url)
        let source = CanonicalArtifactReferenceV1(id: "original-song", role: "musicvideo.original-song",
            path: "audio/song.wav", sha256: FileDigest.sha256(of: bytes))
        let song = Clip(mediaRef: "native-song", mediaType: .audio, sourceClipType: .audio, startFrame: 0, durationFrames: 240)
        let track = Track(type: .audio, clips: [song])
        var timeline = Timeline(); timeline.tracks = [track]
        var manifest = MediaManifest(); manifest.songAnchorAssetId = song.mediaRef
        manifest.intakeRoleByAssetID[song.mediaRef] = "song"
        manifest.entries = [.init(id: song.mediaRef, name: "Song", type: .audio, source: .project(relativePath: "media/song.wav"), duration: 8)]
        let media = [PipelineProductionAssemblyWriter.ExistingMedia(id: song.mediaRef, path: "media/song.wav", url: url, type: .audio)]
        func replaced() throws -> String? {
            try PipelineProductionMusicMix.startupSongTrack(timeline: timeline, manifest: manifest, media: media, source: source)
        }
        // The user placed the whole song exactly as the app would.
        #expect(try replaced() == track.id)
        try PipelineProductionMusicMix.requireNoForeignTracks(timeline, owned: [track.id])

        // An edited clip is the user's, whoever placed it.
        let edits: [(inout Clip) -> Void] = [
            { $0.durationFrames = 210; $0.trimEndFrame = 30 }, { $0.durationFrames = 210; $0.trimStartFrame = 30 },
            { $0.durationFrames = 120 }, { $0.volume = 0.5 }, { $0.mediaRef = "other" },
        ]
        for placed in [nil, song] {
            manifest.songAnchorClip = placed
            for (index, edit) in edits.enumerated() {
                for start in [0, 30] {
                    timeline.tracks = [track]
                    edit(&timeline.tracks[0].clips[0])
                    timeline.tracks[0].clips[0].startFrame = start
                    #expect(try replaced() == nil, "edit \(index) at \(start)")
                    #expect(throws: (any Error).self) { try PipelineProductionMusicMix.requireNoForeignTracks(timeline, owned: []) }
                }
            }
            // Position alone does not make the app's clip the user's; a clip the user placed counts only at the start.
            timeline.tracks = [track]
            timeline.tracks[0].clips[0].startFrame = 30
            #expect(try replaced() == (placed == nil ? nil : track.id))
        }
        // The app's own clip is found beside a user's cut and after saving; it needs no matching length.
        manifest.entries[0].duration = 4
        let cut = Track(type: .audio, clips: [Clip(mediaRef: song.mediaRef, mediaType: .audio, sourceClipType: .audio, startFrame: 30, durationFrames: 30)])
        timeline.tracks = [cut, track]
        manifest = try JSONDecoder().decode(MediaManifest.self, from: JSONEncoder().encode(manifest))
        timeline = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(timeline))
        #expect(try replaced() == track.id)
        manifest.songAnchorClip = nil
        #expect(try replaced() == nil)
        manifest.songAnchorClip = song
        timeline.tracks = [track]
        timeline.tracks[0].clips.append(Clip(mediaRef: "other", mediaType: .audio, sourceClipType: .audio, startFrame: 240, durationFrames: 30))
        #expect(throws: (any Error).self) {
            try PipelineProductionMusicMix.startupSongTrack(timeline: timeline, manifest: manifest, media: media, source: source)
        }
        timeline.tracks = [track, Track(type: .text, clips: [.init(mediaRef: "title", mediaType: .text, sourceClipType: .text, startFrame: 0, durationFrames: 30)])]
        #expect(throws: (any Error).self) { try PipelineProductionMusicMix.requireNoForeignTracks(timeline, owned: [track.id]) }
        timeline.tracks = [track]
        try Data("changed native source".utf8).write(to: url)
        #expect(throws: (any Error).self) {
            try PipelineProductionMusicMix.startupSongTrack(timeline: timeline, manifest: manifest, media: media, source: source)
        }
    }

    @Test("An effect inserted in front of the app's song leaves the production cut ready", arguments: ["inserted", "undone", "redone"])
    @MainActor func insertInFrontOfSong(history: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("song.wav")
        let bytes = Data("actual native song bytes".utf8)
        try bytes.write(to: url)
        let source = CanonicalArtifactReferenceV1(id: "original-song", role: "musicvideo.original-song",
            path: "audio/song.wav", sha256: FileDigest.sha256(of: bytes))
        let song = Clip(mediaRef: "native-song", mediaType: .audio, sourceClipType: .audio, startFrame: 0, durationFrames: 240)
        let songTrack = Track(type: .audio, clips: [song]), effectTrack = Track(type: .audio)
        let editor = EditorViewModel()
        editor.timeline.tracks = [songTrack, effectTrack]
        editor.mediaManifest.songAnchorAssetId = song.mediaRef
        editor.mediaManifest.songAnchorClip = song
        editor.mediaManifest.intakeRoleByAssetID[song.mediaRef] = "song"
        let effect = MediaAsset(url: root.appendingPathComponent("effect.wav"), type: .audio, name: "Effect", duration: 1)
        let undo = UndoManager()
        editor.undoManager = undo
        editor.rippleInsertClips(specs: [.init(asset: effect, durationFrames: 30, trimStartFrame: nil, trimEndFrame: nil)],
            trackIndex: 1, atFrame: 0)
        if history != "inserted" { undo.undo() }
        if history == "redone" { undo.redo() }
        #expect(editor.clipFor(id: song.id)?.startFrame == (history == "undone" ? 0 : 30))

        let replaced = try PipelineProductionMusicMix.startupSongTrack(timeline: editor.timeline, manifest: editor.mediaManifest,
            media: [.init(id: song.mediaRef, path: "media/song.wav", url: url, type: .audio)], source: source)
        #expect(replaced == songTrack.id)
        try PipelineProductionMusicMix.requireNoForeignTracks(editor.timeline, owned: Set([replaced, effectTrack.id].compactMap { $0 }))
    }
}
