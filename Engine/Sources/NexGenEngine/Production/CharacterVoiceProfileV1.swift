import Foundation

/// A character's voice on ElevenLabs text-to-speech: the voice preset and the performance stability the director
/// chose for it (post-audio-legal ch. 18, knowledge 3.6.0). The agent records the dial here so the voice keeps the
/// same performance across scenes. It lives beside the Bible; the Bible's types are unchanged.
public struct CharacterVoiceProfileV1: Codable, Sendable, Equatable {
    /// The Bible character the profile belongs to.
    public let characterID: String
    /// The voice preset; nil keeps the model's default voice.
    public let voice: String?
    /// The ElevenLabs voice stability the director chose for this character.
    public let stability: Double
    public let note: String?

    private enum CodingKeys: String, CodingKey {
        case characterID = "character_id"
        case voice
        case stability
        case note
    }

    public init(characterID: String, voice: String?, stability: Double, note: String? = nil) {
        self.characterID = characterID
        self.voice = voice
        self.stability = stability
        self.note = note
    }
}

/// The project's character voice profiles, `bible/voice-profiles.v1.json`.
public struct CharacterVoiceProfilesV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "character-voice-profiles/v1"

    public let schema: String
    /// Increases with every recorded change.
    public let revision: Int
    /// One profile per character, sorted by character ID.
    public let profiles: [CharacterVoiceProfileV1]

    public init(schema: String = CharacterVoiceProfilesV1.schemaVersion, revision: Int, profiles: [CharacterVoiceProfileV1]) {
        self.schema = schema
        self.revision = revision
        self.profiles = profiles
    }

    public func profile(for characterID: String) -> CharacterVoiceProfileV1? {
        profiles.first { $0.characterID == characterID }
    }
}

/// What one spoken line uses for a character, and the profile change it records.
public struct CharacterVoiceChoiceV1: Sendable, Equatable {
    public let voice: String?
    public let stability: Double?
    /// The profile to record: set when the line states a stability that differs from the recorded one.
    public let record: CharacterVoiceProfileV1?

    public init(voice: String?, stability: Double?, record: CharacterVoiceProfileV1?) {
        self.voice = voice
        self.stability = stability
        self.record = record
    }
}

public enum CharacterVoiceProfileStoreV1 {
    public static let path = "bible/voice-profiles.v1.json"

    /// The recorded profiles; an empty set at revision 0 when none was recorded yet.
    public static func load(dataRoot: URL) throws -> CharacterVoiceProfilesV1 {
        guard FileManager.default.fileExists(atPath: PipelineLayout.url(path, in: dataRoot).path) else {
            return CharacterVoiceProfilesV1(revision: 0, profiles: [])
        }
        let value = try JSONArtifactStore(dataRoot: dataRoot).load(CharacterVoiceProfilesV1.self, at: path)
        try validate(value)
        return value
    }

    /// A line's voice and stability for `characterID`. A stated stability is the director's choice for the
    /// character and becomes its recorded profile when it differs; without one, the recorded stability applies,
    /// and the recorded voice when the line names none.
    public static func choose(
        characterID: String,
        voice: String?,
        stability: Double?,
        recorded: CharacterVoiceProfileV1?
    ) -> CharacterVoiceChoiceV1 {
        if let stability {
            let chosenVoice = voice ?? recorded?.voice
            let profile = CharacterVoiceProfileV1(characterID: characterID, voice: chosenVoice, stability: stability,
                                                  note: recorded?.note)
            return CharacterVoiceChoiceV1(voice: chosenVoice, stability: stability,
                                          record: profile == recorded ? nil : profile)
        }
        guard let recorded else { return CharacterVoiceChoiceV1(voice: voice, stability: nil, record: nil) }
        return CharacterVoiceChoiceV1(voice: voice ?? recorded.voice, stability: recorded.stability, record: nil)
    }

    /// Records a character's profile, replacing an earlier one for the same character. The character must be a
    /// Bible character.
    @discardableResult
    public static func record(_ profile: CharacterVoiceProfileV1, bible: Bible, dataRoot: URL) throws -> CharacterVoiceProfilesV1 {
        guard bible.characters.contains(where: { $0.id == profile.characterID }) else {
            throw GateBlocked("Voice profile: \(profile.characterID) is not a Bible character.")
        }
        let current = try load(dataRoot: dataRoot)
        guard current.profile(for: profile.characterID) != profile else { return current }
        let profiles = (current.profiles.filter { $0.characterID != profile.characterID } + [profile])
            .sorted { $0.characterID < $1.characterID }
        let next = CharacterVoiceProfilesV1(revision: current.revision + 1, profiles: profiles)
        try validate(next)
        try JSONArtifactStore(dataRoot: dataRoot).save(next, to: path)
        return next
    }

    static func validate(_ value: CharacterVoiceProfilesV1) throws {
        guard value.schema == CharacterVoiceProfilesV1.schemaVersion, value.revision >= 0,
              Set(value.profiles.map(\.characterID)).count == value.profiles.count,
              value.profiles.allSatisfy({ profile in
                  !profile.characterID.isEmpty && profile.stability.isFinite && profile.voice?.isEmpty != true
              }) else {
            throw GateBlocked("The character voice profiles at \(path) are invalid.")
        }
    }
}
