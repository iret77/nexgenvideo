import Foundation

/// Direct client for the ElevenLabs API (api.elevenlabs.io). Used whenever the user has entered an
/// ElevenLabs key in Settings → Providers, so their EL account is billed directly instead of routing
/// through fal's hosted endpoints (which need the fal key). All generation endpoints return raw audio
/// bytes; we pin mp3_44100_128 so the bytes match the .mp3 placeholder the generation flow creates.
actor ElevenLabsClient {
    let apiKey: String
    private let session: URLSession

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.session = session
    }

    struct Audio: Sendable {
        let data: Data
        let cost: GenerationProviderCost?
    }

    /// The fal-hosted ElevenLabs endpoints this client can also run directly.
    static let directFalEndpointIDs: Set<String> = [
        "fal-ai/elevenlabs/tts/multilingual-v2",
        "fal-ai/elevenlabs/sound-effects",
        "fal-ai/elevenlabs/music",
    ]
    static let curatedTTSModelID = "eleven_multilingual_v2"

    struct Model: Sendable, Equatable {
        let id: String
        let name: String
        let canDoTextToSpeech: Bool
        let requiresAlphaAccess: Bool
    }

    private static let base = "https://api.elevenlabs.io/v1"
    private static let outputFormat = "mp3_44100_128"

    /// name → voice_id, fetched once from GET /v1/voices and cached for the client's lifetime.
    private var voiceIds: [String: String]?

    // MARK: - Generation

    /// POST /v1/text-to-speech/{voice_id} — body { text, model_id, voice_settings? }, returns audio bytes.
    /// `stability` is the director's performance choice; nil sends no voice settings, so the voice's stored
    /// settings apply. The client never sets a value of its own.
    func textToSpeech(
        text: String,
        voiceName: String,
        modelID: String = ElevenLabsClient.curatedTTSModelID,
        stability: Double? = nil
    ) async throws -> Audio {
        let voiceId: String
        let body: [String: Any]
        // No generation request has been sent yet, so nothing can still run at ElevenLabs.
        do {
            body = try Self.textToSpeechBody(text: text, modelID: modelID, stability: stability)
            voiceId = try await resolveVoiceId(named: voiceName)
        } catch { throw ProviderRunEndedError(message: error.localizedDescription) }
        return try await post(path: "text-to-speech/\(voiceId)", body: body)
    }

    /// The text-to-speech request body. `voice_settings.stability` is present only when the director chose a value.
    static func textToSpeechBody(text: String, modelID: String, stability: Double?) throws -> [String: Any] {
        var body: [String: Any] = ["text": text, "model_id": modelID]
        if let stability {
            guard stability.isFinite else {
                throw GenerationBackendError.transport("The voice stability must be a finite number.")
            }
            body["voice_settings"] = ["stability": stability]
        }
        return body
    }

    /// POST /v1/sound-generation — body { text, duration_seconds? (0.5–30, nil = auto) }.
    func soundEffect(text: String, durationSeconds: Double?) async throws -> Audio {
        var body: [String: Any] = ["text": text]
        if let durationSeconds {
            body["duration_seconds"] = min(30.0, max(0.5, durationSeconds))
        }
        return try await post(path: "sound-generation", body: body)
    }

    /// POST /v1/music — body { prompt, music_length_ms (3000–600000), force_instrumental }.
    func music(prompt: String, lengthMs: Int, forceInstrumental: Bool) async throws -> Audio {
        try await post(path: "music", body: [
            "prompt": prompt,
            "music_length_ms": min(600_000, max(3000, lengthMs)),
            "force_instrumental": forceInstrumental,
        ])
    }

    // MARK: - Models

    /// GET /v1/models; an HTTP rejection throws `.api` so a rejected key differs from a transient failure.
    func models() async throws -> [Model] {
        guard let url = URL(string: "\(Self.base)/models") else {
            throw GenerationBackendError.transport("Invalid ElevenLabs endpoint: models")
        }
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let detail = String(data: data.prefix(500), encoding: .utf8) ?? ""
            throw GenerationBackendError.api(
                status: status,
                code: "\(status)",
                message: "ElevenLabs model list returned HTTP \(status): \(detail)"
            )
        }
        guard let models = Self.parseModels(data) else {
            throw GenerationBackendError.transport("ElevenLabs: could not parse the model list")
        }
        return models
    }

    /// Accepts a bare array or a `{"models": [...]}` object; skips items without a `model_id`.
    static func parseModels(_ data: Data) -> [Model]? {
        let json = try? JSONSerialization.jsonObject(with: data)
        guard let items = (json as? [[String: Any]])
                ?? ((json as? [String: Any])?["models"] as? [[String: Any]]) else { return nil }
        return items.compactMap { item in
            guard let id = item["model_id"] as? String, !id.isEmpty else { return nil }
            return Model(
                id: id,
                name: (item["name"] as? String) ?? id,
                canDoTextToSpeech: (item["can_do_text_to_speech"] as? Bool) ?? false,
                requiresAlphaAccess: (item["requires_alpha_access"] as? Bool) ?? false
            )
        }
    }

    // MARK: - Voices

    /// The catalog carries voice *names* ("Rachel"); the API wants voice_ids. GET /v1/voices lists
    /// the account's voices (premade ones included) — matched case-insensitively by name.
    private func resolveVoiceId(named name: String) async throws -> String {
        if let cached = voiceIds?[name.lowercased()] { return cached }
        let data = try await get(path: "voices")
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let voices = obj["voices"] as? [[String: Any]] else {
            throw GenerationBackendError.transport("ElevenLabs: could not parse voice list")
        }
        var mapping: [String: String] = [:]
        for voice in voices {
            if let n = voice["name"] as? String, let id = voice["voice_id"] as? String {
                mapping[n.lowercased()] = id
            }
        }
        voiceIds = mapping
        guard let id = mapping[name.lowercased()] else {
            throw GenerationBackendError.transport(
                "ElevenLabs: voice \u{201C}\(name)\u{201D} not found in your account's voice list")
        }
        return id
    }

    // MARK: - HTTP

    private func post(path: String, body: [String: Any]) async throws -> Audio {
        guard let url = URL(string: "\(Self.base)/\(path)?output_format=\(Self.outputFormat)") else {
            throw GenerationBackendError.transport("Invalid ElevenLabs endpoint: \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        try await PaidSend.requireApproval()
        return try await send(request)
    }

    private func get(path: String) async throws -> Data {
        guard let url = URL(string: "\(Self.base)/\(path)") else {
            throw GenerationBackendError.transport("Invalid ElevenLabs endpoint: \(path)")
        }
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        return try await send(request).data
    }

    private func send(_ request: URLRequest) async throws -> Audio {
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            // Error bodies are JSON ({"detail": …}); surface them so failures are diagnosable.
            let detail = String(data: data.prefix(500), encoding: .utf8) ?? ""
            // A timeout or server error does not prove the generation stopped; only a rejection does.
            guard status != 408, status < 500 else {
                throw GenerationBackendError.transport("ElevenLabs HTTP \(status): \(detail)")
            }
            throw ProviderRunEndedError(
                message: "ElevenLabs HTTP \(status): \(detail)",
                cost: ProviderReportedCost.elevenLabs(characterCost: http?.value(forHTTPHeaderField: "character-cost"))
            )
        }
        return Audio(
            data: data,
            cost: ProviderReportedCost.elevenLabs(characterCost: http?.value(forHTTPHeaderField: "character-cost"))
        )
    }
}
