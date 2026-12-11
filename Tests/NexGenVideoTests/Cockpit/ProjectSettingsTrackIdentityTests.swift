import Foundation
import Testing
@testable import NexGenVideo

@Suite("Project Init track display")
@MainActor
struct ProjectSettingsTrackIdentityTests {
    @Test func assigningOrReplacingTheSongReloadsTheTrackDisplay() {
        let editor = EditorViewModel()
        let empty = ProjectSettingsView.trackIdentity(of: editor)

        let first = MediaAsset(url: URL(fileURLWithPath: "/project/media/first.wav"), type: .audio, name: "first")
        editor.mediaAssets.append(first)
        #expect(ProjectSettingsView.trackIdentity(of: editor) == empty)
        editor.mediaManifest.songAnchorAssetId = first.id
        let assigned = ProjectSettingsView.trackIdentity(of: editor)
        #expect(assigned != empty)

        let unrelated = MediaAsset(url: URL(fileURLWithPath: "/project/media/clip.mov"), type: .video, name: "clip")
        editor.mediaAssets.append(unrelated)
        #expect(ProjectSettingsView.trackIdentity(of: editor) == assigned)

        let replacement = MediaAsset(url: URL(fileURLWithPath: "/project/media/second.wav"), type: .audio, name: "second")
        editor.mediaAssets.append(replacement)
        editor.mediaManifest.songAnchorAssetId = replacement.id
        let replaced = ProjectSettingsView.trackIdentity(of: editor)
        #expect(replaced != assigned)
        #expect(replaced.songURL == replacement.url)
    }
}
