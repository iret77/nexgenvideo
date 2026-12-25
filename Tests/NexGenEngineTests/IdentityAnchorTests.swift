import Foundation
import Testing
@testable import NexGenEngine

@Suite("identity anchors")
struct IdentityAnchorTests {
    static func shot(_ id: String, section: String?, start: Double, chars: [String]) throws -> Shot {
        try Shot(id: id, section: section, timeStart: start, timeEnd: start + 4, durationS: 4,
                 type: .performance, description: "d", visualPrompt: "p", mood: "m",
                 characterRefs: chars, keyframeStrategy: .start)
    }

    static func shotlist(_ shots: [Shot]) throws -> Shotlist {
        try Shotlist(
            schema_: shotlistSchemaVersion, mode: .beat, project: "p",
            song: try Song(title: "t", audioPath: "audio/s.wav", analysisPath: "analysis/s.json",
                           bpm: 120, tempoMultiplier: 1, durationS: 180),
            generated: "t", generator: "g", shots: shots)
    }

    @Test("first (section, character) shot is the anchor; later same-section shots inherit it")
    func picksAndInherits() throws {
        let sl = try Self.shotlist([
            try Self.shot("s001", section: "verse", start: 0, chars: ["hero"]),
            try Self.shot("s002", section: "verse", start: 4, chars: ["hero", "rival"]),
            try Self.shot("s003", section: "chorus", start: 8, chars: ["hero"]),
        ])
        let map = IdentityAnchor.pickIdentityAnchors(sl)

        #expect(IdentityAnchor.isAnchorFor(map, shotId: "s001", characterId: "hero"))
        #expect(!IdentityAnchor.isAnchorFor(map, shotId: "s002", characterId: "hero"))
        #expect(IdentityAnchor.isAnchorFor(map, shotId: "s002", characterId: "rival"))

        #expect(IdentityAnchor.inheritedAnchorShots(map, shotId: "s001").isEmpty)
        #expect(IdentityAnchor.inheritedAnchorShots(map, shotId: "s002") == ["s001"])
        // Section change resets — the chorus hero is a fresh anchor, inherits nothing.
        #expect(IdentityAnchor.inheritedAnchorShots(map, shotId: "s003").isEmpty)
    }
}
