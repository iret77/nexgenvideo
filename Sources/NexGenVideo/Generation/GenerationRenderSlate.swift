import Foundation
import NexGenEngine

/// Facts of a 3.6.0 prompt that only its compiler knows: the director-readable intent, the two halves
/// of the crew choices, the prompt-package revision and, for asset orders, the asset's tag and
/// operation. Every field enters the Render Slate as given; without facts the slate keeps the rows
/// the generation package itself can state and omits the rest (no placeholders).
///
/// WP4 owns this: the 3.6.0 compile result supplies it (`PreparedGeneration.renderSlateFacts`).
struct RenderSlateCompileFactsV1: Sendable, Equatable {
    /// One director-readable line: shot, action, decisive creative constraint (opens with
    /// `Canon: DRAFT — approve the treatment before running` while the treatment is unapproved).
    let intent: String
    let crewChoices: RenderSlateV1.CrewChoices
    /// The prompt-package revision for this subject, platform-model and operation: 1 for the first
    /// prompt, the next number for a rewrite, unchanged for a rerun of the same text.
    let promptRevision: Int
    /// Asset prompts only: the asset's @tag without `@` (the Shot-ID slot) and its operation
    /// (`SHEET`, `PLATE`, `ANGLE`).
    let assetSubject: String?
    let operation: RenderSlateV1.RenderID.Operation?
    /// One line per reference in slot order from the reference plan (`@tag`, what it is, its one job).
    let inputs: [RenderSlateV1.Input]?
    /// The prompt carries a documented music-bleed escalation (video-prompting 12b).
    let musicBleed: Bool
    let handoff: String?
}

extension GenerationPackageV1 {
    /// The production-knowledge revision of the project a package is prepared for: its pin, or
    /// 3.1.1 when it has none or has no pipeline.
    static func knowledgeRevision(home: URL?) throws -> ProductionKnowledgeRevisionV1 {
        guard let root = home.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return .legacy }
        return try ProductionKnowledgePinStoreV1.revision(dataRoot: root)
    }

    /// The 22e platform token of an NGV provider; nil where the grammar defines none.
    static func renderPlatform(_ provider: GenerationProvider) -> RenderSlateV1.RenderID.Platform? {
        switch provider {
        case .higgsfield: return .higgsfield
        case .fal: return .fal
        case .runway: return .runway
        case .openart: return .openArt
        case .google: return .gemini
        case .elevenlabs, .marble, .ace: return nil
        }
    }

    /// The 22e operation token of a package; nil when the package alone cannot name it (an asset
    /// still needs its order type from the compiler).
    static func renderOperation(_ payload: Payload) -> RenderSlateV1.RenderID.Operation? {
        switch payload.operation {
        case "upscale": return .upscale
        case VideoSourceOperationV1.extendForward.rawValue, VideoSourceOperationV1.extendBackward.rawValue:
            return .videoExtension
        case VideoSourceOperationV1.transform.rawValue: return .videoEdit
        case "generate_video":
            let referenced = payload.referenceRoles.contains { ["image_reference", "video_reference", "audio_reference"].contains($0) }
            return referenced ? .omniReference : .textToVideo
        case "generate_image": return payload.binding.shotId == "none" ? nil : .shotStill
        default: return nil
        }
    }

    /// The Render Slate of a package prepared in a 3.6.0 project: video and still prompts only.
    /// The Lint row is counted from `payload.prompt`; settings come from the prepared provider request.
    static func renderSlate(
        payload: Payload,
        parameters: BackendGenerationParams,
        projectTitle: String?,
        modelName: String,
        facts: RenderSlateCompileFactsV1?,
        authorship: RenderSlateV1.Authorship
    ) throws -> RenderSlateV1? {
        let medium: RenderSlateV1.Medium
        let settings: [RenderSlateV1.Setting]
        switch parameters {
        case .video(let video) where payload.modality == "video":
            medium = .video
            settings = [
                .init(kind: .ratio, value: video.aspectRatio),
                .init(kind: .resolution, value: video.resolution ?? ""),
                .init(kind: .duration, value: video.duration.seconds.map { "\($0) s" } ?? "auto"),
                .init(kind: .audio, value: video.generateAudio ? "on" : "off"),
            ]
        case .image(let image) where payload.modality == "image":
            medium = .still
            settings = [
                .init(kind: .ratio, value: image.aspectRatio),
                .init(kind: .resolution, value: image.resolution ?? ""),
                .init(kind: .outputCount, value: String(image.numImages)),
            ]
        default:
            return nil
        }
        guard !payload.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        var renderID: RenderSlateV1.RenderID?
        // The Render ID needs the project title, a Shot ID (or an asset's tag), a 22e platform and the
        // compiler's prompt-package revision; without any of them the row is held, never invented.
        if let facts, let project = projectTitle.flatMap(RenderSlateV1.RenderID.projectToken(fromTitle:)),
           let subject = facts.assetSubject ?? (payload.binding.shotId == "none" ? nil : payload.binding.shotId),
           let platform = renderPlatform(payload.target.provider),
           let model = RenderSlateV1.RenderID.modelToken(fromName: modelName),
           let operation = facts.operation ?? renderOperation(payload) {
            renderID = try? RenderSlateV1.RenderID(
                project: project, subject: subject, platform: platform, model: model,
                operation: operation, revision: facts.promptRevision
            )
        }

        let intent = facts?.intent ?? Self.firstLine(payload.intent) ?? Self.firstLine(payload.prompt) ?? ""
        let transport = payload.target.transport == .mcp ? "MCP" : "API"
        let receipt: String
        switch payload.routeReceipt.state {
        case .liveChecked:
            receipt = "live-checked: " + payload.routeReceipt.checks
                .map { "\($0.scope.rawValue) \($0.source) @ \($0.observedAt)" }.joined(separator: ", ")
        case .fromReference:
            receipt = "from reference, not live-checked; confirm model and mode before running"
        }
        let runIn = "\(payload.target.provider.displayName) → \(transport) → \(payload.target.endpoint) → "
            + "\(modelName) → \(payload.operation) — \(receipt)"

        let inputs = facts?.inputs ?? zip(payload.references, payload.referenceRoles).map { reference, role in
            RenderSlateV1.Input(
                handle: reference.displayName ?? reference.assetID,
                what: reference.type,
                job: Self.referenceJob(role)
            )
        }

        return try RenderSlateV1(
            prompt: payload.prompt,
            medium: medium,
            authorship: authorship,
            renderID: renderID,
            intent: intent,
            crewChoices: facts?.crewChoices,
            runIn: runIn,
            settings: settings,
            musicBleed: facts?.musicBleed ?? false,
            inputs: inputs,
            storeIn: Self.storeIn(payload.destination),
            handoff: facts?.handoff
        )
    }

    static func firstLine(_ text: String) -> String? {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    /// What a reference slot does in the request: a reference, or a literal frame (SKILL rule 1).
    static func referenceJob(_ role: String) -> String {
        switch role {
        case "start_frame": return "literal start frame"
        case "end_frame": return "literal end frame"
        case "image_reference": return "image reference (not a start frame)"
        case "video_reference": return "video reference"
        case "audio_reference": return "audio reference"
        case "source_video": return "source video"
        case "image_mask": return "edit mask"
        default: return role.replacingOccurrences(of: "_", with: " ")
        }
    }

    static func storeIn(_ destination: Destination) -> String? {
        switch destination.kind {
        case "media_library": return "NGV media library"
        case "timeline":
            return destination.startFrame.map { "NGV timeline at frame \($0)" } ?? "NGV timeline"
        case "replace_clip": return destination.clipID.map { "NGV timeline, replacing clip \($0)" }
        default: return nil
        }
    }
}
