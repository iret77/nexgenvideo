import Foundation
import Testing
@testable import NexGenEngine

@Suite("Character voice profiles keep the director's stability (3.6.0)")
struct CharacterVoiceProfileTests {
    @Test func aRecordedStabilityIsReusedForTheCharactersNextLine() throws {
        let root = try dataRoot()
        let bible = try fixtureBible()
        let first = CharacterVoiceProfileStoreV1.choose(characterID: "anna", voice: "Rachel", stability: 0.3, recorded: nil)
        let profile = try #require(first.record)
        #expect(profile == CharacterVoiceProfileV1(characterID: "anna", voice: "Rachel", stability: 0.3))
        try CharacterVoiceProfileStoreV1.record(profile, bible: bible, dataRoot: root)

        let stored = try CharacterVoiceProfileStoreV1.load(dataRoot: root)
        #expect(stored.revision == 1)
        let next = CharacterVoiceProfileStoreV1.choose(characterID: "anna", voice: nil, stability: nil,
                                                       recorded: stored.profile(for: "anna"))
        #expect(next == CharacterVoiceChoiceV1(voice: "Rachel", stability: 0.3, record: nil))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("bible/voice-profiles.v1.json").path))
    }

    @Test func aChangedStabilityReplacesTheRecordedOne() throws {
        let root = try dataRoot()
        let bible = try fixtureBible()
        try CharacterVoiceProfileStoreV1.record(.init(characterID: "anna", voice: "Rachel", stability: 0.3),
                                                bible: bible, dataRoot: root)
        let recorded = try CharacterVoiceProfileStoreV1.load(dataRoot: root).profile(for: "anna")
        let same = CharacterVoiceProfileStoreV1.choose(characterID: "anna", voice: nil, stability: 0.3, recorded: recorded)
        #expect(same.record == nil)
        let changed = CharacterVoiceProfileStoreV1.choose(characterID: "anna", voice: nil, stability: 0.7, recorded: recorded)
        #expect(changed == CharacterVoiceChoiceV1(voice: "Rachel", stability: 0.7,
            record: CharacterVoiceProfileV1(characterID: "anna", voice: "Rachel", stability: 0.7)))
        try CharacterVoiceProfileStoreV1.record(try #require(changed.record), bible: bible, dataRoot: root)
        let stored = try CharacterVoiceProfileStoreV1.load(dataRoot: root)
        #expect(stored.revision == 2)
        #expect(stored.profiles == [CharacterVoiceProfileV1(characterID: "anna", voice: "Rachel", stability: 0.7)])
    }

    @Test func withoutAProfileTheLineIsUnchanged() throws {
        let root = try dataRoot()
        #expect(try CharacterVoiceProfileStoreV1.load(dataRoot: root) == CharacterVoiceProfilesV1(revision: 0, profiles: []))
        #expect(CharacterVoiceProfileStoreV1.choose(characterID: "anna", voice: "Aria", stability: nil, recorded: nil)
            == CharacterVoiceChoiceV1(voice: "Aria", stability: nil, record: nil))
    }

    @Test func onlyBibleCharactersGetAProfile() throws {
        let root = try dataRoot()
        #expect(throws: GateBlocked.self) {
            try CharacterVoiceProfileStoreV1.record(.init(characterID: "ghost", voice: nil, stability: 0.5),
                                                    bible: try fixtureBible(), dataRoot: root)
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("bible/voice-profiles.v1.json").path))
    }

    private func dataRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-profiles-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func fixtureBible() throws -> Bible {
        try Bible(project: "fixture", generated: "2026-12-11", generator: "test",
                  characters: [try Character(id: "anna", name: "Anna", visualPrompt: "A woman in a grey coat.",
                                             referenceImages: ["bible/anna.png"])])
    }
}
