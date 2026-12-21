import Foundation
import NexGenEngine

/// Facts of a 3.6.0 prompt that only its compiler knows: the director-readable intent, the two halves
/// of the crew choices, the prompt-package revision and, for asset orders, the asset's tag and
/// operation. Every field enters the Render Slate as given; a nil field leaves its row to what the
/// generation package itself can state, or omits it (no placeholders).
///
/// `GenerationController.prepare` sets it (`PreparedGeneration.renderSlateFacts`) from the compile
/// result: the steering and the prompt-package revision recorded in `ProductionCompiledPromptStore`.
struct RenderSlateCompileFactsV1: Sendable, Equatable {
    /// One director-readable line: shot, action, decisive creative constraint (opens with
    /// `Canon: DRAFT — approve the treatment before running` while the treatment is unapproved).
    let intent: String?
    let crewChoices: RenderSlateV1.CrewChoices?
    /// The prompt-package revision for this subject and platform-model (`P<nn>`): 1 for the first
    /// prompt, the next number for a rewrite, unchanged for a rerun of the same text. Nil holds the
    /// Render ID row.
    let promptRevision: Int?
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

extension RenderSlateCompileFactsV1 {
    /// The facts of a compiled 3.6.0 video prompt. `steering` is nil when the compile is unknown
    /// (a raw prompt), which holds the Crew choices row; `record` is the prompt's entry in the
    /// production store, which alone knows the prompt-package revision; `musicBleed` is a documented
    /// music-bleed repeat on the shot (video-prompting 12b).
    static func compiledVideo(intent: String, steering: [PromptSteeringV1]?,
                              record: ProductionCompiledPromptStore.Record?,
                              musicBleed: Bool) -> RenderSlateCompileFactsV1 {
        RenderSlateCompileFactsV1(
            intent: GenerationPackageV1.firstLine(intent),
            crewChoices: steering.map { Self.crewChoices(steering: $0) },
            promptRevision: record?.promptRevision,
            assetSubject: nil, operation: nil, inputs: nil, musicBleed: musicBleed, handoff: nil
        )
    }

    /// Crew choices of the economy doctrine (rule 14): the model-owned axes the prompt leaves out are
    /// left to the model; each steered axis is decided by the crew, with its reason and basis.
    static func crewChoices(steering: [PromptSteeringV1]) -> RenderSlateV1.CrewChoices {
        let steered = Set(steering.map(\.axis))
        return RenderSlateV1.CrewChoices(
            leftToModel: PromptSteeringAxisV1.allCases.filter { !steered.contains($0) }.map { axisLabel($0) },
            decidedByCrew: steering.map { item in
                "\(axisLabel(item.axis)) (\(reasonLabel(item.reason)): \(item.basis.trimmingCharacters(in: .whitespacesAndNewlines)))"
            }
        )
    }

    static func axisLabel(_ axis: PromptSteeringAxisV1) -> String {
        switch axis {
        case .camera: return "the camera line"
        case .continuityLocks: return "the continuity locks"
        case .matchActionCue: return "the match-action cue"
        case .rescueCut: return "the rescue cut"
        }
    }

    static func reasonLabel(_ reason: PromptSteeringReasonV1) -> String {
        switch reason {
        case .canon: return "canon"
        case .deliberateLook: return "deliberate look"
        case .failedBatch: return "failed batch"
        }
    }
}

extension GenerationController {
    /// The Render Slate facts of a video prompt compiled in a 3.6.0 project; nil otherwise. The
    /// steering comes from the prompt's production-store record, else from the agent's compile recipe,
    /// else from the host compile (which steers nothing). A raw prompt, or one without a planned shot,
    /// has no plan axes to leave out, so its Crew choices are held. The prompt-package revision exists
    /// only in the store record.
    static func renderSlateFacts(
        _ request: GenerationRequest, compiledPrompt: String, binding: PromptBinding,
        recipe: GenerationCompileRecipe?, home: URL?
    ) throws -> RenderSlateCompileFactsV1? {
        guard request.modality == .video, !compiledPrompt.isEmpty,
              let root = home.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return nil }
        let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: root)
        guard revision.appliesEconomyDoctrine else { return nil }
        let record = try ProductionCompiledPromptStore.recorded(binding: binding, modelID: request.modelId,
                                                                text: compiledPrompt, dataRoot: root)
        let steering: [PromptSteeringV1]?
        if let record {
            steering = record.steering ?? []
        } else if binding.shotId == "none" {
            steering = nil
        } else if request.origin == .agentTool {
            steering = request.rawPrompt ? nil : recipe.map { $0.steering ?? [] }
        } else {
            steering = []
        }
        return RenderSlateCompileFactsV1.compiledVideo(
            intent: recipe?.intent ?? request.intent, steering: steering, record: record,
            musicBleed: try documentedMusicBleed(shotID: binding.shotId, rules: .init(revision: revision), dataRoot: root)
        )
    }

    /// Video-prompting 12b: the music-bleed escalation (`--music-bleed`) applies only on a documented
    /// repeat, music appearing twice; without one the flag stays off, so a restated exclusion fails.
    /// A take documents music when its review rejects the audio pass with an observation naming music.
    nonisolated static func musicBleedDocumented(reviewFindings: [[TakeReview.Finding]],
                                                 rules: VideoPromptLintV1.RuleSet = .v3_6_0) -> Bool {
        reviewFindings.filter { findings in
            findings.contains { finding in
                finding.pass == .audio && finding.verdict == .rejected
                    && VideoPromptLintV1.mentionsMusic(finding.observation, rules: rules)
            }
        }.count >= 2
    }

    /// The reviewed preview and final takes of `shotID` against `musicBleedDocumented`.
    static func documentedMusicBleed(shotID: String, rules: VideoPromptLintV1.RuleSet, dataRoot: URL) throws -> Bool {
        guard shotID != "none" else { return false }
        let project = try YAMLArtifactStore(dataRoot: dataRoot).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
        var reviewFindings: [[TakeReview.Finding]] = []
        for phase in ["preview", "final"] {
            for id in try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: project, phase: phase).takeIDs {
                let take = try PipelineRenderTakeStore.take(id: id, dataRoot: dataRoot, phase: phase)
                guard take.shotID == shotID, let review = try TakeReview.recorded(take: take, dataRoot: dataRoot) else { continue }
                reviewFindings.append(review.findings)
            }
        }
        return musicBleedDocumented(reviewFindings: reviewFindings, rules: rules)
    }
}

extension GenerationPackageV1 {
    /// The production-knowledge revision of the project a package is prepared for: its pin, or
    /// 3.1.1 when it has none or has no pipeline.
    static func knowledgeRevision(home: URL?) throws -> ProductionKnowledgeRevisionV1 {
        guard let root = home.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return .legacy }
        return try ProductionKnowledgePinStoreV1.revision(dataRoot: root)
    }

    /// The opening of the `Intent` row of a prompt written from an unapproved treatment (rule 14).
    static let canonDraftPrefix = "Canon: DRAFT — approve the treatment before running"

    /// SKILL rule 14: while the treatment is not approved, a prompt written from it for a planned shot
    /// is the agent's DRAFT and its Render Slate says so. A prompt without a planned shot is not
    /// written from the treatment; a pipeline without a gates record has no approval either.
    static func canonIsDraft(home: URL?, shotID: String) throws -> Bool {
        guard shotID != "none", let root = home.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return false }
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(PipelineLayout.gatesFile).path) else {
            return true
        }
        return !(try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile).get("treatment").approved)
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

    /// Kling 4.x admits one style exclusion beside the style statement (SKILL rule 6, ch. 14): a
    /// prompt compiled in the Kling 4.x container, or one routed to a Kling 4.x model (model id and
    /// endpoint, as the dialect registry reads them). A slate exists only in a 3.6.0 project, where
    /// Kling 4.x compiles in its own container. The package re-checks it on decode.
    static func admitsKling4StyleExclusion(_ payload: Payload) -> Bool {
        payload.binding.promptDialectID == "kling-4"
            || PromptDialectRegistry.isKling4(
                [payload.target.modelId, payload.target.endpoint].joined(separator: " ").lowercased()
            )
    }

    /// The Render Slate of a package prepared in a 3.6.0 project: video and still prompts only.
    /// The Lint row is counted from `payload.prompt`; settings come from the prepared provider request.
    static func renderSlate(
        payload: Payload,
        parameters: BackendGenerationParams,
        projectTitle: String?,
        modelName: String,
        facts: RenderSlateCompileFactsV1?,
        canonDraft: Bool,
        authorship: RenderSlateV1.Authorship,
        revision knowledgeRevision: ProductionKnowledgeRevisionV1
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
        if let facts, let revision = facts.promptRevision,
           let project = projectTitle.flatMap(RenderSlateV1.RenderID.projectToken(fromTitle:)),
           let subject = facts.assetSubject ?? (payload.binding.shotId == "none" ? nil : payload.binding.shotId),
           let platform = renderPlatform(payload.target.provider),
           let model = RenderSlateV1.RenderID.modelToken(fromName: modelName),
           let operation = facts.operation ?? renderOperation(payload) {
            renderID = try? RenderSlateV1.RenderID(
                project: project, subject: subject, platform: platform, model: model,
                operation: operation, revision: revision
            )
        }

        let line = facts?.intent ?? Self.firstLine(payload.intent) ?? Self.firstLine(payload.prompt) ?? ""
        let intent = !canonDraft ? line : line.isEmpty ? Self.canonDraftPrefix : Self.canonDraftPrefix + ". " + line
        // The route declaration comes from the package's route receipt; the pinned evidence only
        // supplies the stored KEY a not-live-checked route cites (WP10).
        let runIn = try GenerationRouteDeclaration(
            receipt: payload.routeReceipt, modelName: modelName, operation: payload.operation,
            knowledge: EngineProductionKnowledgeResourcesV1.loadArchive(revision: knowledgeRevision)
        ).receiptLine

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
            lintRules: .init(revision: knowledgeRevision),
            musicBleed: facts?.musicBleed ?? false,
            admitsStyleExclusion: admitsKling4StyleExclusion(payload),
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
