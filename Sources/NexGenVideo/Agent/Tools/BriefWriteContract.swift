import Foundation
import NexGenEngine

/// The agent-facing field contract for the `write_brief` tool (#247). One ordered list is the single
/// source that drives BOTH the tool's input schema AND its drift test — enum options are read from the
/// engine `Brief` enums' `.allCases`, never hand-typed, so the schema cannot drift from the type.
///
/// Server-owned fields (`schema`, `project`, `generated`, `generator`) are deliberately ABSENT here:
/// the executor injects them, and their omission from `allowedKeys` makes the agent supplying one a
/// rejected unknown key.
enum BriefWriteContract {

    enum Kind {
        case string
        case bool
        case double
        case stringArray
        /// Options come from `EnumType.allCases.map(\.rawValue)` — never a literal list.
        case enumField(options: [String])
        case enumArray(options: [String])

        var typeWord: String {
            switch self {
            case .string: return "a string"
            case .bool: return "a boolean"
            case .double: return "a number"
            case .stringArray: return "an array of strings"
            case .enumField, .enumArray: return "one of the allowed values"
            }
        }

        var options: [String]? {
            switch self {
            case .enumField(let o), .enumArray(let o): return o
            default: return nil
            }
        }
    }

    struct Field {
        let key: String
        let kind: Kind
        let required: Bool
        let description: String

        var enumOptions: [String]? { kind.options }

        var schemaProperty: [String: Any] {
            switch kind {
            case .string:
                return ["type": "string", "description": description]
            case .bool:
                return ["type": "boolean", "description": description]
            case .double:
                return ["type": "number", "description": description]
            case .stringArray:
                return ["type": "array", "items": ["type": "string"], "description": description]
            case .enumField(let options):
                return ["type": "string", "enum": options, "description": description]
            case .enumArray(let options):
                return ["type": "array", "items": ["type": "string", "enum": options], "description": description]
            }
        }
    }

    /// Every cut mode; `generic` is the engine's mode for projects without a pack (#99). Listed here because
    /// `Brief.projectMode` is a plain `String` the decoder accepts unchecked.
    static let briefProjectModes: [String] = Mode.allCases.filter { $0 != .generic }.map(\.rawValue)

    /// Ordered agent-facing fields. Wire keys match `Brief.CodingKeys`; enum options come from
    /// `.allCases`. `required` marks the fields the `Brief` decoder has NO default for.
    static let fields: [Field] = [
        Field(key: "mission", kind: .enumField(options: Mission.allCases.map(\.rawValue)),
              required: true, description: "Distribution intent. Use 'other' + mission_other for anything unlisted."),
        Field(key: "mission_other", kind: .string, required: false,
              description: "Free text when mission is 'other'."),
        Field(key: "target_platform", kind: .string, required: true,
              description: "Where it ships (YouTube / TikTok / IG / Vimeo / festival / …)."),
        Field(key: "target_audience", kind: .string, required: false,
              description: "Optional audience note."),
        Field(key: "aspect_ratio", kind: .enumField(options: AspectRatio.allCases.map(\.rawValue)),
              required: true, description: "Output aspect ratio. Use 'other' + aspect_ratio_other for unlisted."),
        Field(key: "aspect_ratio_other", kind: .string, required: false,
              description: "Free text when aspect_ratio is 'other'."),
        Field(key: "project_mode", kind: .enumField(options: briefProjectModes),
              required: true, description: "Cut mode."),
        Field(key: "frame_image_model", kind: .enumField(options: FrameImageModel.allCases.map(\.rawValue)),
              required: false, description: "Image model for stills/bible sheets. Resolve against the host's registered models."),
        Field(key: "frame_image_model_other", kind: .string, required: false,
              description: "Required when frame_image_model is 'other'. Use the host image catalog ID from list_models (catalog_model_id), never a display name."),
        Field(key: "bible_image_model", kind: .enumField(options: FrameImageModel.allCases.map(\.rawValue)),
              required: false, description: "High-consistency model for bible sheets (hybrid routing). Use 'other' + bible_image_model_other for a catalog model that is not listed; omit both to use the frame image model."),
        Field(key: BriefBibleImageModel.key, kind: .string, required: false,
              description: "Required when bible_image_model is 'other'. Use the host image catalog ID from list_models (catalog_model_id), never a display name."),
        Field(key: "budget_eur", kind: .double, required: false,
              description: "Planning budget in EUR (default 50). Must be > 0."),
        Field(key: "concept_type", kind: .enumField(options: ConceptType.allCases.map(\.rawValue)),
              required: true, description: "Concept type. Use 'other' + concept_type_other for unlisted."),
        Field(key: "concept_type_other", kind: .string, required: false,
              description: "Free text when concept_type is 'other'."),
        Field(key: "visual_medium", kind: .enumField(options: VisualMedium.allCases.map(\.rawValue)),
              required: true, description: "Rendering register. Everything except live_action_realistic requires visual_medium_notes."),
        Field(key: "visual_medium_other", kind: .string, required: false,
              description: "Free text when visual_medium is 'other'."),
        Field(key: "visual_medium_notes", kind: .string, required: false,
              description: "Concrete style sentence. REQUIRED for every visual_medium except live_action_realistic."),
        Field(key: "tone", kind: .enumArray(options: ToneTag.allCases.map(\.rawValue)),
              required: false, description: "Tone tags (multi-select)."),
        Field(key: "tone_other", kind: .string, required: false,
              description: "Free text for tones outside the vocabulary."),
        Field(key: "style_references", kind: .stringArray, required: false,
              description: "Concrete visual references (videos, films, directors)."),
        Field(key: "figures", kind: .enumField(options: FigurePresence.allCases.map(\.rawValue)),
              required: true, description: "Who is on screen. Use 'other' + figures_other for unlisted."),
        Field(key: "figures_other", kind: .string, required: false,
              description: "Free text when figures is 'other'."),
        Field(key: "figure_count_hint", kind: .string, required: false,
              description: "Optional count hint."),
        Field(key: "lyrics_integration", kind: .enumField(options: LyricsIntegration.allCases.map(\.rawValue)),
              required: true, description: "How lyrics map to visuals. Use 'other' + lyrics_integration_other for unlisted."),
        Field(key: "lyrics_integration_other", kind: .string, required: false,
              description: "Free text when lyrics_integration is 'other'."),
        Field(key: "final_resolution", kind: .enumField(options: VideoResolution.allCases.map(\.rawValue)),
              required: false, description: "Final render resolution. A production workflow binds it to the project resolution; omit it there."),
        Field(key: "cut_handles_mode", kind: .enumField(options: CutHandlesMode.allCases.map(\.rawValue)),
              required: false, description: "Cut-handles override (default with_overlap). Ask it as extra footage before and after each shot: with_overlap orders it with every generated video the model can deliver that long, except videos that run on a song phrase or extend another video; back_to_back orders the planned length, and a shot with a planned fade or crossfade gets the longer length you set in the Shot List."),
        Field(key: "director_pattern", kind: .string, required: false,
              description: "Chosen director pattern id (optional)."),
        Field(key: "allow_text_overlays", kind: .bool, required: false,
              description: "Allow rendered text overlays / title cards (default false)."),
        Field(key: "notes", kind: .string, required: false,
              description: "Free notes."),
    ]

    static let requiredKeys: [String] = fields.filter(\.required).map(\.key)

    static let allowedKeys: Set<String> = Set(fields.map(\.key))

    static func bindFrameImageModel(_ brief: inout Brief, models: [ImageModelConfig]) throws {
        guard brief.frameImageModel == .other else {
            guard brief.frameImageModelOther?.contains(where: { !$0.isWhitespace }) == true else {
                brief.frameImageModelOther = nil
                return
            }
            throw ToolError("Brief rejected. frame_image_model_other names a second model beside frame_image_model "
                + "'\(brief.frameImageModel.rawValue)'. Omit it, or set frame_image_model to 'other'. Nothing was written.")
        }
        guard let id = brief.frameImageModelOther,
              let model = BriefImageModelBinding.catalogMatch(id, in: models, allowDisplayName: false).model else {
            throw ToolError("Brief rejected. Set frame_image_model_other to one exact image catalog_model_id "
                + "from list_models.production_routes. Nothing was written.")
        }
        brief.frameImageModelOther = model.id
    }

    /// The exact catalog model behind bible_image_model 'other'; nil when the role names a listed model or none.
    static func bibleImageModelID(_ brief: Brief, supplied: String?, models: [ImageModelConfig]) throws -> String? {
        guard brief.bibleImageModel == .other else {
            guard supplied?.contains(where: { !$0.isWhitespace }) == true else { return nil }
            throw ToolError("Brief rejected. bible_image_model_other needs bible_image_model 'other'. "
                + "Omit it, or set bible_image_model to 'other'. Nothing was written.")
        }
        guard let supplied,
              let model = BriefImageModelBinding.catalogMatch(supplied, in: models, allowDisplayName: false).model else {
            throw ToolError("Brief rejected. Set bible_image_model_other to one exact image catalog_model_id "
                + "from list_models.production_routes. Nothing was written.")
        }
        return model.id
    }

    static func field(_ key: String) -> Field? {
        fields.first { $0.key == key }
    }
}

/// The catalog model of the Bible images role. The engine's Brief type is fixed for the packs, so the host keeps
/// this one key beside it in brief.yaml.
enum BriefBibleImageModel {
    static let key = "bible_image_model_other"

    private struct Record: Decodable {
        let modelID: String?
        enum CodingKeys: String, CodingKey { case modelID = "bible_image_model_other" }
    }

    static func read(dataRoot: URL) throws -> String? {
        let url = PipelineLayout.url(PipelineLayout.briefFile, in: dataRoot)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let value = try YAMLCoding.decode(Record.self, from: url).modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    static func yaml(_ brief: Brief, modelID: String?) throws -> String {
        let yaml = try YAMLCoding.encode(brief)
        guard brief.bibleImageModel == .other, let modelID else { return yaml }
        return yaml + (yaml.hasSuffix("\n") ? "" : "\n") + (try YAMLCoding.encode([key: modelID]))
    }
}

/// The project's resolution is the one source of the Brief's final_resolution in a production workflow.
enum BriefResolutionBinding {
    /// The smallest generation resolution that covers the project size without upscaling; nil above 1080p.
    static func resolution(width: Int, height: Int) -> VideoResolution? {
        switch min(width, height) {
        case 1...720: return .res720p
        case 721...1080: return .res1080p
        default: return nil
        }
    }

    static func bind(_ args: [String: Any], width: Int, height: Int) throws -> [String: Any] {
        guard let bound = resolution(width: width, height: height) else {
            throw ToolError("brief rejected — the project resolution \(width) × \(height) exceeds what generation delivers. "
                + "Generation delivers up to 1080p and the Brief has no upscale route. Tell the user to choose 720p or 1080p "
                + "in Project Settings, then re-call write_brief without final_resolution. Nothing was written.")
        }
        if let supplied = args["final_resolution"], supplied as? String != bound.rawValue {
            throw ToolError("brief rejected — field `final_resolution`: the host binds it to the project resolution "
                + "(\(bound.rawValue), set in Project Settings). Omit it and never ask the user for a resolution; a change "
                + "goes through Project Settings. Nothing was written; fix and re-call.")
        }
        var boundArgs = args
        boundArgs["final_resolution"] = bound.rawValue
        return boundArgs
    }

    /// The most lines a model delivers when that is less than `resolution`, because no upscale route follows; nil when it
    /// reaches the resolution or does not state what it offers.
    static func shortfall(_ resolution: VideoResolution, offered: [String]?) -> Int? {
        guard let offered, !offered.isEmpty else { return nil }
        let heights = offered.compactMap(Self.lines)
        guard heights.count == offered.count, let most = heights.max(), let needed = Self.lines(resolution.rawValue), most < needed else { return nil }
        return most
    }

    /// Which model a shot uses is open until Shot List, so a preferred model that falls short is named and never refuses the Brief.
    static func preferenceNote(_ resolution: VideoResolution, model: VideoModelConfig?) -> String? {
        guard let model, let most = shortfall(resolution, offered: model.resolutions) else { return nil }
        return "\(model.displayName), the preferred video model, delivers up to \(most)p, but the project is \(resolution.rawValue). "
            + "Shot List refuses it for a generated shot. Tell the user once: another video model or a lower resolution in "
            + "Project Settings. The Brief stays valid."
    }

    /// Refuses a plan whose video model cannot reach the Brief's resolution. A shot keeps the model it already has in the plan in place.
    static func requireRoutes(in proposal: PipelineProductionPlanWriter.Proposal, candidates: [PipelineProductionPlanWriter.CandidateInput],
                              brief: VideoResolution, inPlace: () -> PipelineProductionPlanWriter.Proposal?) throws {
        let short = proposal.shots.enumerated().compactMap { index, input -> (input: PipelineProductionPlanWriter.ShotProposal, message: String)? in
            guard input.execution.sourceMode != .imported, ShotDeliveryModeResolverV1.resolve(input.execution) == .providerVideo,
                  let most = shortfall(brief, offered: PipelineProductionPlanWriter.selectedCandidate(input, in: candidates)?
                      .target?.binding?.resolvedVideoCapabilities?.resolutions) else { return nil }
            return (input, "Shot \(index + 1): the selected video model delivers up to \(most)p, but the Brief asks for \(brief.rawValue). Choose another video model.")
        }
        guard !short.isEmpty else { return }
        let kept = inPlace()?.shots ?? []
        let refused = short.filter { item in
            !kept.contains {
                $0.execution.id == item.input.execution.id && $0.selectedModelID == item.input.selectedModelID
                    && $0.selectedOffering == item.input.selectedOffering
            }
        }
        guard refused.isEmpty else { throw GateBlocked(refused.map { $0.message }.joined(separator: "\n")) }
    }

    /// What a planned video orders for the Brief: the smallest value a model offers that reaches its resolution, or the
    /// model's highest when none does; nil when the offer cannot be compared.
    static func order(_ resolution: VideoResolution, offered: [String]?) -> String? {
        guard let offered, let needed = lines(resolution.rawValue) else { return nil }
        let known = offered.compactMap { value in lines(value).map { (value: value, lines: $0) } }
        if let reaching = known.filter({ $0.lines >= needed }).min(by: { $0.lines < $1.lines }) { return reaching.value }
        return known.count == offered.count ? known.max(by: { $0.lines < $1.lines })?.value : nil
    }

    /// The resolution of a planned video. Another one than the Brief's is refused, because it changes quality and price.
    static func ordering(_ requested: String?, brief: VideoResolution, offered: [String]?) throws -> String? {
        guard let order = Self.order(brief, offered: offered) else { return requested }
        guard let requested, !requested.isEmpty, lines(requested) != lines(order) else { return order }
        throw GateBlocked("The shot orders \(requested); the Brief asks for \(brief.rawValue). Leave the resolution out and the shot orders \(order).")
    }

    static func isHigher(_ resolution: String?, than other: String?) -> Bool {
        guard let new = resolution.flatMap(lines), let old = other.flatMap(lines) else { return false }
        return new > old
    }

    private static func lines(_ resolution: String) -> Int? {
        let value = resolution.lowercased()
        if value.hasSuffix("p") { return Int(value.dropLast()) }
        return ["1k": 1080, "2k": 1440, "4k": 2160, "8k": 4320][value]
    }

    /// What keeps the Brief and the project from agreeing on one resolution; nil when they agree or no Brief exists.
    /// Above 1080p an approved Brief stays valid: the project then only exports larger.
    static func mismatch(brief: VideoResolution, briefIsOpen: Bool, width: Int, height: Int) -> String? {
        guard let project = resolution(width: width, height: height) else {
            return briefIsOpen ? "The project is larger than 1080p, which generation does not deliver. Choose 720p or 1080p in Project Settings." : nil
        }
        guard project != brief else { return nil }
        return briefIsOpen
            ? "The project is now \(project.rawValue), but the Brief says \(brief.rawValue). Update the Brief or change the resolution back in Project Settings."
            : "The project is now \(project.rawValue), but the approved Brief says \(brief.rawValue). Change the resolution back in Project Settings, or reopen the Brief."
    }

    @MainActor
    static func currentBlock(phase: String, dataRoot: URL, editor: EditorViewModel) throws -> String? {
        let url = PipelineLayout.url(PipelineLayout.briefFile, in: dataRoot)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let brief = try YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile)
        return mismatch(brief: brief.finalResolution, briefIsOpen: phase == "brief",
            width: editor.timeline.width, height: editor.timeline.height)
    }

    /// Why no planned video may be ordered now: the project and its approved Brief name different resolutions.
    @MainActor
    static func orderBlock(editor: EditorViewModel) throws -> String? {
        guard editor.declaredProductionContract != nil || editor.declaredPluginBinding != nil,
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return nil }
        return try currentBlock(phase: "render", dataRoot: root, editor: editor)
    }

    @MainActor
    static func preferredModel(editor: EditorViewModel, models: [VideoModelConfig]) -> VideoModelConfig? {
        editor.projectModelPreferences.shotVideoModelID.flatMap { id in models.first { $0.id == id } }
    }

    /// A Brief question about resolution re-asks what Project Settings already decided.
    static func asksForResolution(_ dialog: AgentDialog) -> Bool {
        dialog.sections.contains { section in
            if section.id.lowercased().contains("resolution") { return true }
            guard case .choices(let options, _) = section.kind else { return false }
            return options.contains { option in
                [option.id, option.label, option.shortLabel].contains { value in
                    value.range(of: #"(?i)\b(\d{3,4}p|[248]k|uhd|full ?hd)\b"#, options: .regularExpression) != nil
                }
            }
        }
    }
}
