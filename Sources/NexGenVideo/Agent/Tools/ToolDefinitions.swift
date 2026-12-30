import Foundation
import MCP
import NexGenEngine

enum ToolName: String, CaseIterable, Sendable {
    case getTimeline = "get_timeline"
    case manageMarkers = "manage_markers"
    case getProductionKnowledge = "get_production_knowledge"
    case getMedia = "get_media"
    case addClips = "add_clips"
    case insertClips = "insert_clips"
    case removeClips = "remove_clips"
    case removeTracks = "remove_tracks"
    case reorderTrack = "reorder_track"
    case moveClips = "move_clips"
    case setClipProperties = "set_clip_properties"
    case setKeyframes = "set_keyframes"
    case splitClip = "split_clip"
    case rippleTrim = "ripple_trim"
    case slipClip = "slip_clip"
    case rippleDeleteRanges = "ripple_delete_ranges"
    case removeWords = "remove_words"
    case syncAudio = "sync_audio"
    case undo = "undo"
    case addTexts = "add_texts"
    case addCaptions = "add_captions"
    case exportProject = "export_project"
    case showDialog = "show_dialog"
    case showBlocks = "show_blocks"
    case showResultSummary = "show_result_summary"
    case recordPromptTechnique = "record_prompt_technique"
    case recordStoryVariants = "record_story_variants"
    case recordImageVerdict = "record_image_verdict"
    case compilePrompt = "compile_prompt"
    case compileStoryboardSketch = "compile_storyboard_sketch"
    case assignStoryboardSketch = "assign_storyboard_sketch"
    case generateVideo = "generate_video"
    case generateImage = "generate_image"
    case prepareGenerationBatch = "prepare_generation_batch"
    case getGenerationBatches = "get_generation_batches"
    case generateAudio = "generate_audio"
    case upscaleMedia = "upscale_media"
    case importMedia = "import_media"
    case listModels = "list_models"
    case proposeModel = "propose_model"
    case inspectMedia = "inspect_media"
    case getTranscript = "get_transcript"
    case inspectTimeline = "inspect_timeline"
    case searchMedia = "search_media"
    case applyColor = "apply_color"
    case applyEffect = "apply_effect"
    case inspectColor = "inspect_color"
    case proposeColorMatch = "propose_color_match"
    case proposeMediaOrganization = "propose_media_organization"
    case proposeCaptionRevision = "propose_caption_revision"
    case listFolders = "list_folders"
    case createFolder = "create_folder"
    case moveToFolder = "move_to_folder"
    case renameMedia = "rename_media"
    case renameFolder = "rename_folder"
    case deleteMedia = "delete_media"
    case deleteFolder = "delete_folder"
    case sendFeedback = "send_feedback"
    // Production-pipeline (engine) tools — native as of M7, formerly the Python `engine` MCP.
    case getProjectState = "get_project_state"
    case listPhases = "list_phases"
    case getBible = "get_bible"
    case runSanity = "run_sanity"
    case approveGate = "approve_gate"
    case rewind = "rewind"
    case estimateCost = "estimate_cost"
    case showArtifact = "show_artifact"
    case runPhase = "run_phase"
    case suggestPatterns = "suggest_patterns"
    case recordAffect = "record_affect"
    case getPattern = "get_pattern"
    case attachSong = "attach_song"
    case nextRenderShot = "next_render_shot"
    case recordRender = "record_render"
    case getRenderManifest = "get_render_manifest"
    case getFramesManifest = "get_frames_manifest"
    case saveFrameAudit = "save_frame_audit"
    case getFrameAudit = "get_frame_audit"
    case cropToAspect = "crop_to_aspect"
    case extractScene3dPovs = "extract_scene3d_povs"
    case assembleTimeline = "assemble_timeline"
    case getLedger = "get_ledger"
    case setLedgerAttribute = "set_ledger_attribute"
    case lockLedgerAttribute = "lock_ledger_attribute"
    case removeLedgerAttribute = "remove_ledger_attribute"
    case resolveModel = "resolve_model"
    case getUIContract = "get_ui_contract"
    case setGateState = "set_gate_state"
    case runProviderTool = "run_provider_tool"
    case listProjectFiles = "list_project_files"
    case copyProjectFile = "copy_project_file"
    case writeAnalysisInterpretation = "write_analysis_interpretation"
    case writeBrief = "write_brief"
    case writeProductionDesign = "write_production_design"
    case writeTreatment = "write_treatment"
    case writeScript = "write_script"
    case writeStoryboardBundle = "write_storyboard_bundle"
    case writeShotPlanningDraft = "write_shot_planning_draft"
    case prepareProductionAssets = "prepare_production_assets"
    case getRenderReviewInputs = "get_render_review_inputs"
    case writeBible = "write_bible"
    case writeShotlist = "write_shotlist"

    /// Filesystem writers that must dirty the live project before execution.
    var isDurableWrite: Bool {
        switch self {
        // Approving gate tools defer their write to the user's later click.
        case .compilePrompt, .compileStoryboardSketch, .assignStoryboardSketch, .getRenderReviewInputs, .generateVideo, .generateImage, .prepareGenerationBatch, .prepareProductionAssets, .generateAudio, .upscaleMedia, .importMedia,
             .rewind, .runPhase, .recordRender, .recordAffect, .saveFrameAudit,
             .setLedgerAttribute, .lockLedgerAttribute, .removeLedgerAttribute,
             .attachSong, .copyProjectFile, .extractScene3dPovs, .writeBrief,
             .writeAnalysisInterpretation,
             .writeProductionDesign, .writeTreatment, .writeBible,
             .writeScript, .writeStoryboardBundle, .writeShotPlanningDraft,
             .writeShotlist, .cropToAspect, .assembleTimeline, .runSanity,
             .recordStoryVariants, .recordPromptTechnique, .recordImageVerdict:
            return true
        case .nextRenderShot:
            return true
        default:
            return false
        }
    }

    /// The phase whose WORK this tool performs — the hard gate refuses it until every earlier phase is
    /// approved. `nil` ⇒ ungated (read-only / cross-cutting / `init` / `rewind` / the approval tools).
    func advancingPhase(args: [String: Any]) -> String? {
        switch self {
        case .runPhase:
            let p = (args["phase"] as? String)?.trimmingCharacters(in: .whitespaces)
            return (p?.isEmpty == false) ? p : nil
        case .attachSong,
             .writeAnalysisInterpretation: return "analysis"
        case .recordAffect, .writeBrief:  return "brief"
        case .writeProductionDesign:      return "production_design"
        case .writeTreatment:             return "treatment"
        case .writeScript:                return "script"
        case .writeStoryboardBundle:      return "storyboard"
        case .writeShotPlanningDraft:     return "shot_planning"
        case .writeBible:                 return "bible"
        case .writeShotlist:              return "shotlist"
        case .runSanity:                  return "sanity"
        case .extractScene3dPovs:         return "bible"
        case .saveFrameAudit:             return "frames"
        case .nextRenderShot, .recordRender:
            return args["phase"] as? String == "frames" ? "frames" : "render"
        case .assembleTimeline:           return "render"
        default:                          return nil
        }
    }

    var usesCurrentPipelinePhase: Bool {
        switch self {
        case .compileStoryboardSketch, .assignStoryboardSketch, .getRenderReviewInputs, .prepareProductionAssets, .compilePrompt, .generateVideo, .generateImage, .prepareGenerationBatch, .generateAudio,
             .upscaleMedia, .importMedia, .runProviderTool, .copyProjectFile,
             .cropToAspect, .setLedgerAttribute, .lockLedgerAttribute,
             .removeLedgerAttribute:
            return true
        default:
            return false
        }
    }

    var isCanonicalArtifactWriter: Bool {
        switch self {
        case .writeAnalysisInterpretation, .writeBrief, .writeProductionDesign,
             .writeTreatment, .writeBible, .writeShotlist,
             .writeScript, .writeStoryboardBundle, .writeShotPlanningDraft:
            true
        default:
            false
        }
    }

    var writesPhaseArtifact: Bool {
        switch self {
        case .recordRender, .writeAnalysisInterpretation, .writeBrief,
             .writeProductionDesign, .writeTreatment,
             .writeBible, .writeShotlist, .writeScript, .writeStoryboardBundle,
             .writeShotPlanningDraft, .runSanity, .saveFrameAudit:
            true
        default:
            false
        }
    }

    var invalidatesPhaseState: Bool {
        self == .attachSong || self == .recordAffect || writesPhaseArtifact
    }
}

struct AgentTool: @unchecked Sendable {
    let name: ToolName
    let description: String
    let inputSchema: [String: Any]
}

enum ToolDefinitions {
    // Nearly every turn reads project state, works the phase gate, asks or reports, or compiles and generates.
    static let core: Set<ToolName> = [
        .getTimeline, .getProjectState, .runPhase, .showArtifact, .approveGate, .setGateState,
        .showDialog, .showBlocks, .showResultSummary, .compilePrompt, .generateImage, .generateVideo,
    ]

    static let all: [AgentTool] = base + [
        AgentTool(name: .prepareGenerationBatch,
            description: "Prepare multiple image/video requests for one native Approve X requests decision. Does not generate or approve spending. Each request must carry its unchanged compile_prompt output, or compile_storyboard_sketch output for a Storyboard v2 moment. Pass compiledPrompt as prompt and keep compileToken and shotId unchanged; each Storyboard request also keeps its own storyboardCompileReceipt and numImages=1. Use one stable UUID requestID for reconnect retries; changed requests need a new UUID. Only already available references can be included. If prices are unavailable, the native review offers explicit Approve without estimate, Ask agent to revise, pricing retry and optional model change. Only the user can accept unknown costs. Briefly explain what outputs the user will receive and their purpose; always give a constructive next action when blocked. The host stores exact packages and executes approved items without per-item dialogs. An image request's expected is the line the user reads for it, so omit purpose there; Storyboard sketches and Frames keep a purpose. Give every request without referenceSubject that is not bound to a shot or Storyboard moment a title of at most 32 characters. Read get_generation_batches for progress; never submit the same items separately.",
            inputSchema: objectSchema(properties: [
                "requestID": ["type": "string"],
                "items": ["type": "array", "minItems": 1, "maxItems": 50, "items": ["anyOf": [ToolName.generateImage, .generateVideo].map { tool in
                    objectSchema(properties: [
                        "tool": ["type": "string", "enum": [tool.rawValue]],
                        "purpose": ["type": "string", "minLength": 1, "maxLength": 160, "description": "Brief user-facing output name and purpose in the interface language. No API paths, model IDs or internal artifact keys. Required unless the image request carries expected."],
                        "title": ["type": "string", "minLength": 1, "maxLength": GenerationBatch.Item.titleMaxLength, "description": "Name of the result in the interface language, shown below its picture. Required without referenceSubject when the request has no shot or Storyboard moment."],
                        "request": base.first(where: { $0.name == tool })!.inputSchema,
                    ], required: tool == .generateImage ? ["tool", "request"] : ["tool", "purpose", "request"])
                }]],
            ], required: ["requestID", "items"])),
        AgentTool(name: .getGenerationBatches,
            description: "Read the project's durable approved generation batches and current item states. Includes the pending native manifest when present, and paused with its reason when approved items were not sent and wait for the user. This never submits, retries or approves any generation.",
            inputSchema: objectSchema(properties: ["batchID": ["type": "string", "description": "Optional. Read this exact manifest and journal; omit for compact progress across batches."]]))
    ]

    /// The check of the previous result a repeated image or video carries.
    private static var retakeSchema: [String: Any] {
        var schema = objectSchema(properties: [
            "media": ["type": "string", "description": "Asset ID of the newest result of this target. A check of an older result does not count. For a look or reference image: the rejected or never checked image this run replaces, whatever its name or view is."],
            "cause": ["type": "string", "enum": GenerationRetake.Cause.allCases.map(\.rawValue), "description": "Why that result does not fit: wording, reference, model, or chance. For a video one or two failures are chance. For chance send the same prompt, references and model; otherwise change what caused it."],
            "finding": ["type": "string", "minLength": 1, "maxLength": GenerationRetake.maximumFindingLength, "description": "One sentence: what the previous result shows compared with what it should show and the user's reason. If the user reviewed the take, quote the rejected finding word for word."],
            "change": ["type": "string", "minLength": 1, "maxLength": GenerationRetake.maximumChangeLength, "description": "One short line in the interface language that tells the user everything that changes in this run. Leave out for chance."],
            "observationReceipt": ["type": "string", "description": "Video only, when the user has not reviewed that take: the receipt inspect_media returned for it."],
        ], required: ["media", "cause", "finding"])
        schema["description"] = "Required from the second run on for the same storyboard moment, shot frame, reference view or shot video, and for every look image, and every reference image of the same obligation, after one that was rejected or never checked, also in a batch. First look at the newest result and record it: record_image_verdict for sketches and references, save_frame_audit for frames, inspect_media for videos. If the cause is in approved Storyboard, Shot Planning or Shot List text, do not generate; tell the user and offer the step back. Omit only while this target has no usable result at all, and for free library media. After a failed run, check the newest earlier result that exists."
        return schema
    }

    private static let base: [AgentTool] = [
        AgentTool(
            name: .getProductionKnowledge,
            description: "Find, read, or deterministically recommend complete, versioned production knowledge for the current task. Every call reads the knowledge revision the open project is pinned to. Search returns entry IDs; read returns one complete entry with provenance. read_plan returns exact reads with byte receipts: plan new_project follows the source loading map, plan technique reads one prompting technique and only its shared lint units. evidence lists or reads dated platform, model, legal, source-registry and agent-model evidence with its dates, ledger keys, confidence labels and receipts; evidence never enables a model, route or spend. recommend_style runs the source genre, name, disclosed alias/nearest-match, mood, constraint, harmony, cross-pairing and clash rules and returns at most two candidates as ASSUMED proposals the director decides (safe proposal, informed experiment, or tension with its named cost). Retrieve the selected procedure and its governing exceptions before applying it. Source platform claims are dated evidence, examples are not project canon, and source workflows cannot change the active pack's phase contract. Available in generic projects and format projects.",
            inputSchema: objectSchema(
                properties: [
                    "operation": ["type": "string", "enum": ["search", "read", "read_plan", "evidence", "recommend_style"]],
                    "sourceVersion": ["type": "string", "enum": ProductionKnowledgeRevisionV1.allCases.map(\.rawValue), "description": "Omit to read the open project's pinned knowledge revision. Inside a project it must equal that pin; one project never mixes revisions."],
                    "plan": ["type": "string", "enum": ["new_project", "technique"], "description": "read_plan only. new_project: what to read before the director's first answer, from genre, named_styles, moods and video_model. technique: one prompting technique."],
                    "technique": ["type": "string", "enum": ["A", "B", "C"], "description": "read_plan technique: retrieves this technique and only its shared lint units. This never records, selects or approves the project's technique."],
                    "mediumID": ["type": "string", "description": "Exact medium-row ID from search. Required only for technique C; exactly one physical medium is retrieved."],
                    "video_model": ["type": "string", "description": "read_plan new_project: the video model the director named, if any."],
                    "domain": ["type": "string", "enum": ProductionKnowledgeEvidenceV1.Domain.allCases.map(\.rawValue), "description": "evidence only: platform, model, legal, sources or agent-models. With entryID it must match the record's domain."],
                    "query": ["type": "string", "description": "Search words or a library ID; empty lists the index."],
                    "entryID": ["type": "string", "description": "Exact entry ID from search (library/entry, or a record ID such as W1, a table, template or medium row), or a source citation such as ch. 23a, production-pipeline ch. 8 or renderability §6. Required for read; for evidence it reads one evidence record, and without it evidence lists sections (or every record matching query)."],
                    "offset": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Index offset for search pagination."],
                    "genre": ["type": "string", "description": "Known genre or format signal for recommend_style and read_plan new_project."],
                    "named_styles": ["type": "array", "items": ["type": "string"], "description": "Explicitly named directors, DoPs, or a documented alias for recommend_style and read_plan new_project."],
                    "moods": ["type": "array", "items": ["type": "string"], "description": "Feel or tone words for recommend_style and read_plan new_project."],
                    "constraints": ["type": "array", "items": ["type": "string", "enum": ProductionStyleConstraintV1.allCases.map(\.rawValue)], "description": "Production constraints; these disclose tradeoffs and never silently change the selected style or approve spend."],
                ],
                required: ["operation"]
            )
        ),
        AgentTool(
            name: .getTimeline,
            description: "Always call at the start of a session. Returns project settings (fps, resolution, totalFrames), persistent project markers, track list with types and order, and all clips with their frames and properties. markerId/clipId/trackId values are stable references accepted by mutation tools. Windowed reads return markers intersecting the same half-open frame range.\n\nClip and track fields equal to their defaults are omitted: mediaType 'video', sourceClipType = mediaType, speed 1, volume 1, opacity 1, visual blendMode 'normal', trims/fades 0, identity transform/crop, default textStyle, track muted/hidden false. Text clips never report trims (no source media). blendMode applies only to visual clips (video, image, Lottie, text); nonvisual clips omit it. Unsupported preserved project settings report blendMode 'normal' with blendModeUnsupported true. blendModeContract lists the supported version and modes.\n\nCaption clips (sharing a captionGroupId) come back per track as captionGroups instead of clips entries: properties common to the group are hoisted into 'shared' and each clip is a [clipId, startFrame, durationFrames, text] row (caption box width/height are auto-fit per text and omitted). Rows are capped at 200 per group — when clipCount exceeds the rows shown, page with startFrame/endFrame. Caption clips whose properties deviate from the group appear individually in clips.",

            inputSchema: objectSchema(
                properties: [
                    "startFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Window start (inclusive); only clips intersecting [startFrame, endFrame) are returned. Tracks report totalClips when the window hides some."],
                    "endFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Window end (exclusive)."],
                ]
            )
        ),
        AgentTool(
            name: .manageMarkers,
            description: "Create, update, or delete one persistent timeline marker as one atomic undoable edit. Times are project frames; durationFrames=0 is a point and positive duration is [startFrame,endFrame). Use type=none or color=automatic to clear optional metadata. Markers annotate review, shot, chapter, cue, or general notes; they never replace canonical pipeline artifacts or approvals.",
            inputSchema: markerSchema
        ),
        AgentTool(
            name: .showDialog,
            description: "Present a native structured dialog in the current task interaction dock for an enumerable user decision instead of asking with an option list in prose. It is the one input surface while open. Keep it focused: at most 3 sections; split larger decisions. Write every option from the user's point of view: first person always means the user, different actors must be named, and each outcome must be clear without its icon (for example, 'Create sequences for me' versus 'I'll provide sequences'). Every question is its own section with the question as its label and its own answer control: 'choices' when the answers can be listed, 'text' for a written answer, 'toggle' for on/off. Never put two questions in one section or a question into the intro. Set offersProposals on a text section when the user may prefer suggestions. Phrase an assumption as a suggestion the user can confirm or change; internal markers such as ASSUMED, phrases to type, and question counts in the title or intro are rejected. Use everyday words instead of editing jargon: ask about 'extra footage before and after each shot', never 'handles' or 'back to back', and never mix story and technical questions in one card. Every choices section also shows an 'Other\u{2026}' field for the user's own answer. Close one with allowsCustom false only when its options are complete by nature, such as yes or no or confirming a cost; never to steer the user to your options. Use costHint when confirmation spends money. When the decision is between concrete image assets, call get_media and give every option its exact mediaRef plus a descriptive shortLabel; the card shows clickable thumbnails and the library filename, so never use bare labels such as v1/v2. Format-pack inputs such as the track, lyrics, scripts, prepared identities, and style references are host-owned hard steps: never ask for, combine, replace, or duplicate them with this tool. During Audio Analysis, workflowDecision is mandatory and the host accepts only its two bounded decisions; story, identity, style, and later-phase questions are rejected. At the start of Treatment, workflowDecision=treatment_path is mandatory and must offer agent_proposal before user_supplied; the host words that card. Never require the user to bring a treatment, and after agent_proposal never ask for treatment text or a file in any field. To let the user pick between story variants, first record them with record_story_variants so they appear as cards in the Treatment workspace, then ask with workflowDecision=treatment_variant whose options are exactly those variants; never offer content candidates as bare labels: in every phase, options that only name a candidate, such as Variant A, are rejected. Use fileIntake only for ad-hoc media-library input the workflow did not declare. The sole recovery exception is replacing a track after run_phase(\"analysis\") proved it undecodable: collect one audio file as ordinary media, then call attach_song(media, replace:true). Only one decision may be pending; after calling, STOP and wait for the user's answer. Use projection.timelineRanges for visible timeline spans and projection.reviewShot for generated-frame choices.",
            inputSchema: objectSchema(
                properties: [
                    "imageBatchID": ["type": "string", "description": "For a question about generated images, the exact completed batch ID from get_generation_batches. The host attaches and verifies every completed image and provides Keep all / Regenerate selected controls. In Production Design and Bible, record every image's verdict with record_image_verdict first. An image you advise making again carries its reason as recommendation there; the host marks, counts and preselects it. The intro names no image without such a mark. Do not duplicate those controls in sections."],
                    "title": ["type": "string", "description": "Short imperative title, e.g. 'Shape the B-roll'."],
                    "symbol": ["type": "string", "description": "SF Symbol for the dialog, e.g. 'film'."],
                    "intro": ["type": "string", "description": "One short sentence of context (optional) that is understood without your messages: what the question is about, never where a message is. No questions and no count of the questions; the card shows them."],
                    "costHint": ["type": "string", "description": "Approximate cost of the confirmed step, e.g. '\u{2248} \u{20AC}0.80'."],
                    "confirmLabel": ["type": "string", "description": "Confirm button label (default 'Continue')."],
                    "workflowDecision": [
                        "type": "string",
                        "enum": [
                            "analysis_tempo",
                            "analysis_track_replacement",
                            "treatment_path",
                            "treatment_variant",
                            "storyboard_mode",
                            "storyboard_input",
                            "scene_plan_waiver",
                        ],
                        "description": "Declares a phase-owned bounded decision. No decision asks whether the audio analysis or its interpretation is right: approve_gate asks that. Required for Audio Analysis decisions, the initial Treatment path choice, the Treatment story-variant choice after record_story_variants, the initial Storyboard creation-mode choice, the single Storyboard text intake after user_supplied, and the scene plan waiver after the director asked to skip a scene's continuity plan.",
                    ],
                    "fileIntake": [
                        "type": "object",
                        "additionalProperties": false,
                        "description": "Ad-hoc MEDIA-LIBRARY intake only. Never use it for a format pack's declared workflow inputs except the bounded undecodable-track recovery described by show_dialog.",
                        "properties": [
                            "accept": ["type": "array", "items": ["type": "string"], "description": "Accepted kinds ('audio', 'video', 'image', 'text') or bare file extensions ('mp3', 'wav', 'txt'). Empty \u{21D2} any file."],
                            "prompt": ["type": "string", "description": "Short line shown in the drop well, e.g. 'Choose the source file'."],
                            "multiple": ["type": "boolean", "description": "Allow more than one file. Default false."],
                            "required": ["type": "boolean", "description": "Whether a file is required to confirm. Default true."],
                        ],
                    ],
                    "sections": [
                        "type": "array",
                        "maxItems": AgentDialog.maxSections,
                        "description": "At most 3 focused sections (more is rejected \u{2014} split into separate dialogs).",
                        "items": [
                            "type": "object",
                            "additionalProperties": false,
                            "properties": [
                                "id": ["type": "string", "minLength": 1],
                                "label": ["type": "string", "minLength": 1, "description": "The one question this section asks, in plain words."],
                                "shortLabel": ["type": "string", "description": "Compact transcript key without the question/explanation, e.g. 'Cut rhythm' or 'Shots'. Supply this when label is longer than a short heading."],
                                "type": ["type": "string", "enum": ["choices", "text", "toggle"]],
                                "required": ["type": "boolean", "description": "Whether the card needs an answer here before it can be confirmed. Default true; set false only when you can continue without the answer."],
                                "multiSelect": ["type": "boolean", "description": "choices sections only: several answers may be combined. The control shows it; do not add a hint to the label."],
                                "allowsCustom": ["type": "boolean", "description": "choices sections only: whether the user can write an own answer in an 'Other\u{2026}' field. Default true, on every question of the card. Set false only when the options are complete by nature: yes or no, or confirming a cost. With workflowDecision the default is false; set it as that decision requires."],
                                "multiline": ["type": "boolean", "description": "text sections only: tall field for a longer answer. Default false."],
                                "offersProposals": ["type": "boolean", "description": "text sections only: also show the answer 'Suggest options for me'. When the user picks it, reply with a choices section of concrete suggestions."],
                                "defaultOn": ["type": "boolean", "description": "toggle sections only"],
                                "options": [
                                    "type": "array",
                                    "minItems": 2,
                                    "maxItems": AgentDialog.maxOptionsPerSection,
                                    "items": [
                                        "type": "object",
                                        "additionalProperties": false,
                                        "properties": [
                                            "id": ["type": "string"],
                                            "label": ["type": "string", "description": "Full option meaning, written from the user's point of view. First person always means the user; name any other actor. The chip shows shortLabel, or a host-derived compact label when it is omitted."],
                                            "shortLabel": [
                                                "type": "string",
                                                "maxLength": AgentDialog.maxChoiceDisplayLength,
                                                "description": "Concise chip title without explanatory copy, e.g. 'Phrase'. Maximum \(AgentDialog.maxChoiceDisplayLength) characters.",
                                            ],
                                            "symbol": ["type": "string", "description": "SF Symbol for a non-media option."],
                                            "mediaRef": [
                                                "type": "string",
                                                "minLength": 1,
                                                "description": "Exact image asset ID from get_media. If one option has mediaRef, every option in the section must have a distinct image mediaRef; the card renders selectable thumbnails with persistent filenames.",
                                            ],
                                            "rangeRef": ["type": "string", "description": "Id of a projection.timelineRanges entry this option represents. The option is then picked by clicking its highlighted range on the timeline; keep the label short (it becomes the range's chip)."],
                                        ],
                                        "required": ["label"],
                                    ],
                                ],
                            ],
                            "required": ["id", "label", "type"],
                        ],
                    ],
                    "projection": [
                        "type": "object",
                        "additionalProperties": false,
                        "description": "Canvas projection for choices that are visual objects (A3). Optional.",
                        "properties": [
                            "timelineRanges": [
                                "type": "array",
                                "description": "Candidate spans highlighted on the timeline; reference each from a choices option via rangeRef.",
                                "items": [
                                    "type": "object",
                                    "additionalProperties": false,
                                    "properties": [
                                        "id": ["type": "string", "description": "Stable id; a choices option points at it via rangeRef."],
                                        "label": ["type": "string", "description": "Short label drawn as a chip at the range start."],
                                        "startFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Range start (project frames, inclusive)."],
                                        "endFrame": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame, "description": "Range end (project frames, exclusive; must be > startFrame)."],
                                    ],
                                    "required": ["startFrame", "endFrame"],
                                ],
                            ],
                            "reviewShot": ["type": "string", "description": "Shot id from the production plan to open in the Review gallery while this dialog is pending."],
                        ],
                    ],
                ],
                required: ["title"]
            )
        ),
        AgentTool(
            name: .showBlocks,
            description: "Present one bounded native result document in the transcript instead of a Markdown wall. USE THIS whenever you report state (project status, brief fields, cost); the outcome of a finished phase step goes to show_result_summary. Plain chat text is for genuine conversation only. Interaction stays with show_dialog. Supply version 1 and fixed slot order: optional headline, optional body text, optional status, up to two key-value groups, optional callout. Unknown fields, arbitrary symbols, repeated slots, and invalid ordering are rejected with the exact violation; fix and re-call.",
            inputSchema: objectSchema(
                properties: [
                    "version": [
                        "type": "string",
                        "enum": [AgentBlocks.currentVersion],
                    ],
                    "blocks": [
                        "type": "array",
                        "minItems": 1,
                        "maxItems": AgentBlocks.maxBlocks,
                        "description": "Fixed slot order: optional headline, optional body text, optional status, up to two key-value groups, optional callout.",
                        "items": showBlocksItemSchema,
                    ],
                ],
                required: ["version", "blocks"]
            )
        ),
        AgentTool(
            name: .showResultSummary,
            description: "Present the outcome of the phase step or task you just finished as one native result card in AI activity. Call it once whenever a phase step ends or a task changed the project, before any approval request and before your closing reply; then close with one short sentence that does not repeat its facts, or with nothing when an approval request ends the turn. title is the short outcome, e.g. 'Project set up'. outcome is done, needs_review, or blocked; an open approval is needs_review, and no title or fact asks for approval, because the approval card does. Each fact is one checked result row: kind classifies it, label names it in everyday words, value is the measured or chosen value in words (file names verbatim). The kinds duration, time_range and tempo take numbers instead of value: seconds; startSeconds and endSeconds; or bpm, the perceived tempo. The app writes them as m:ss, m:ss–m:ss and BPM; write a time inside a text as m:ss. state is ok, info, attention, missing, or failed, and the optional note is a short qualifier such as 'from file name'. Use attention only for a finding that degrades the video and that the user should act on, with the note stating the consequence, e.g. 'cuts follow sections, not beats'; a normal pending state such as a model not yet chosen or an item settled in a later step is info; a measurement or analysis step that could not run is missing, or attention when its absence degrades the video. Say what a finding means for the video, e.g. 'Section names are estimates'; never show analyzer names, internal statuses, identifiers, paths or macOS versions. Technical detail belongs in your closing message. Write in the interface language. Presentation only: it never writes project files, approves a gate, or replaces show_dialog. Unknown fields and out-of-range values are rejected with the exact violation; fix and re-call.",
            inputSchema: objectSchema(
                properties: [
                    "title": ["type": "string", "minLength": 1, "maxLength": AgentResultSummary.maxTitleLength],
                    "outcome": ["type": "string", "enum": AgentResultSummary.Outcome.allCases.map(\.rawValue)],
                    "facts": [
                        "type": "array",
                        "minItems": 1,
                        "maxItems": AgentResultSummary.maxFacts,
                        "items": resultFactSchema,
                    ],
                ],
                required: ["title", "outcome", "facts"]
            )
        ),
        AgentTool(
            name: .recordPromptTechnique,
            description: "Internal project decision after Brief and Production Design approval. Record the pinned recommendation without a dialog. An existing decision stays in force unless the user requests a different result in this turn. Read the returned technique instructions before compiling.",
            inputSchema: objectSchema(properties: [
                "technique": ["type": "string", "enum": ProductionTechniqueV1.allCases.map(\.rawValue)],
                "reason": ["type": "string", "minLength": 1, "maxLength": 180, "description": "One plain sentence explaining the visual choice for Decisions."],
                "userDirection": ["type": "string", "minLength": 1, "description": "Only for a later change. Copy the user's current instruction verbatim."],
            ], required: ["technique", "reason"])
        ),
        AgentTool(
            name: .recordImageVerdict,
            description: "Record what you see in generated images before they become references: look images in Production Design and Bible, character, ensemble, prop and location images in Bible, Storyboard sketches in Shot List, and in every other phase any generated image you want to send as a reference (kind image). WRITES. While Frames is open, a generated frame uses save_frame_audit instead. First look at each exact image with inspect_media; for a generated image it also returns expected and, when stored, lettering, referenceShotID and obligationID. Compare the picture with expected and with the requirement of the approved Shot Planning obligation, not with the prompt or the file name. depicts is what is written or pictured on it; the lettering there and in expected has to be in the picture word for word: a sign, headline or place name that is missing or blank while its place is in view, misspelled or invented is a mismatch, and so are subtitles, captions, titles and watermarks. Check every panel, above all details that belong to one side of the body. Send all looked-at images in one call. One verdict covers one image for one target: a Bible entity and view, a look, the moment of a sketch, or the image's own request; an image used for several views or entities needs one verdict each. write_production_design, write_bible and the approval of both phases refuse a generated image without a current match, and assign_storyboard_sketch refuses such a sketch. compile_prompt, generate_image, generate_video and prepare_generation_batch refuse it as a reference of a free request in every phase, except to correct a mismatching image of Production Design or References by editing it: its repeat, for a reference with the same obligation, sends it as a reference image and names it in retake. When an image matches but you still advise making it again, give the reason in recommendation. Mismatches and recommendations are marked at their image and preselected for Regenerate in the image question, so record verdicts before show_dialog shows a generated image. Never regenerate a paid image without the user's decision. Refused entries come back with their reason; the others are saved.",
            inputSchema: objectSchema(properties: [
                "project_dir": projectDirProperty,
                "verdicts": ["type": "array", "minItems": 1, "maxItems": 50, "items": imageVerdictSchema],
            ], required: ["verdicts"])
        ),
        AgentTool(
            name: .recordStoryVariants,
            description: "Treatment only, before the first Treatment exists and after the user chose agent_proposal: record 2–3 materially different story variants as the phase's candidate set. The host shows them side by side as cards in the Treatment workspace and keeps them across resume. Each variant: id (lowercase letters, digits, underscores), title (short card and option label), logline (one sentence), approach (story/performance/abstract approach and look), song_use (Music Video only, required there: how it uses the measured song sections and the lyrics, by section label; leave it out in every other production), key_images (1–4 concrete images). Write in the interface language. Then ask with show_dialog workflowDecision=treatment_variant: one single-select treatment_variant section with Other enabled whose options are exactly these ids and titles, in order, followed by one text section with id direction and required false, which the host words; no projection. write_treatment needs that choice. Recording again replaces the set and needs a new choice. Unknown fields and out-of-range values are rejected with the exact violation; fix and re-call.",
            inputSchema: objectSchema(
                properties: [
                    "variants": [
                        "type": "array",
                        "minItems": TreatmentVariants.minVariants,
                        "maxItems": TreatmentVariants.maxVariants,
                        "items": objectSchema(
                            properties: [
                                "id": ["type": "string", "minLength": 1, "maxLength": TreatmentVariants.maxIDLength, "pattern": "^[a-z0-9_]+$"],
                                "title": ["type": "string", "minLength": 1, "maxLength": TreatmentVariants.maxTitleLength],
                                "logline": ["type": "string", "minLength": 1, "maxLength": TreatmentVariants.maxLoglineLength],
                                "approach": ["type": "string", "minLength": 1, "maxLength": TreatmentVariants.maxApproachLength],
                                "song_use": ["type": "string", "minLength": 1, "maxLength": TreatmentVariants.maxSongUseLength],
                                "key_images": [
                                    "type": "array", "minItems": 1, "maxItems": TreatmentVariants.maxKeyImages,
                                    "items": ["type": "string", "minLength": 1, "maxLength": TreatmentVariants.maxKeyImageLength],
                                ],
                            ],
                            required: ["id", "title", "logline", "approach", "key_images"]
                        ),
                    ],
                ],
                required: ["variants"]
            )
        ),
        AgentTool(
            name: .compilePrompt,
            description: "Compile the final model prompt before generate_* calls. For Storyboard v2 moments, use compile_storyboard_sketch instead and pass its exact output and storyboardCompileReceipt to generate_image. NGV never sends raw prompts to content models. For shotId=\"none\", intent plus optional setting, lighting, and style are free English context. For a planned video shot, the engine ignores all caller action/context slots and projects the current production plan's single primary action, framing, blocking, states, and project truth; camera movement, continuity locks, match-action cue, and rescue cut enter only through the steering of its Render Review. For Frames, start and end alike, intent is the unchanged visual_prompt and frameRole the role from next_render_shot; all other caller context slots are ignored. The tool merges applicable locked directives, rejects production-plan conflicts, enforces model limits, and returns { compiledPrompt, compileToken, shotId, notes, readingTasks }. readingTasks are open checks: read the prompt against each one before generating; when one does not hold, correct the prompt and compile it again. Read every video prompt for a second camera movement too: a shot has one, and a planned shot is corrected in its movementDetail in Shot Planning. Pass compiledPrompt as prompt, compileToken, AND shotId to the generate tool unchanged. The token also binds lyrics, style instructions and the references of a request without a shot: pass them here with the same field names as in the generate call, and compile again when one changes. shotId is REQUIRED: use the current shotlist id from next_render_shot, or literal \"none\" only when the prompt belongs to no shot.",
            inputSchema: objectSchema(
                properties: [
                    "intent": ["type": "string", "description": "English free intent for shotId=\"none\"; for Frames the unchanged visual_prompt from next_render_shot. Planned video action/camera wording is ignored and replaced by the current structured production plan."],
                    "frameRole": ["type": "string", "enum": ["start", "end"], "description": "For production Frames images, always pass the role returned by next_render_shot together with its unchanged visual_prompt. Unavailable for free images or video."],
                    "setting": ["type": "string", "description": "Optional English environment context for shotId=\"none\"; ignored for a planned shot."],
                    "lighting": ["type": "string", "description": "Optional English lighting context for shotId=\"none\"; ignored for a planned shot."],
                    "style": ["type": "string", "description": "Optional English visual-style context for shotId=\"none\"; ignored for a planned shot."],
                    "lyrics": ["type": "string", "description": "Lyrics the audio request will send, in any language. Bound literally, never translated or reworded; pass the same text to generate_audio."],
                    "styleInstructions": ["type": "string", "description": "Delivery instructions the audio request will send. Bound literally; pass the same text to generate_audio."],
                    "startFrameMediaRef": ["type": "string", "description": "shotId=\"none\" only, like every reference field here: bind each reference the generate call will send, with the same field, value and order. In Production Design the host binds the references of the design draft when you name none."],
                    "endFrameMediaRef": ["type": "string", "description": "Bound last frame of a free video."],
                    "sourceVideoMediaRef": ["type": "string", "description": "Bound source video of a free video."],
                    "sourceClipId": ["type": "string", "description": "Clip whose trimmed range of sourceVideoMediaRef is bound."],
                    "referenceImageMediaRefs": ["type": "array", "items": ["type": "string"], "description": "Bound image references of a free video."],
                    "referenceVideoMediaRefs": ["type": "array", "items": ["type": "string"], "description": "Bound video references of a free video."],
                    "referenceAudioMediaRefs": ["type": "array", "items": ["type": "string"], "description": "Bound audio references of a free video."],
                    "referenceMediaRefs": ["type": "array", "items": ["type": "string"], "description": "Bound reference images of a free image."],
                    "referenceProjectPaths": ["type": "array", "items": ["type": "string"], "description": "Bound project-local reference images of a free image."],
                    "maskMediaRef": ["type": "string", "description": "Bound edit mask of a free image."],
                    "referenceShotID": ["type": "string", "minLength": 1, "description": "References images: the shot whose obligation the image fulfils, as in generate_image. With obligationID the prompt states the user's locked decisions about that subject."],
                    "obligationID": ["type": "string", "minLength": 1, "description": "References images: that obligation, as in generate_image."],
                    "depicts": ["type": "string", "minLength": 1, "maxLength": StoryContentClaim.maximumLength, "description": "References images: what is written or pictured on the object, or 'blank', only when Shot Planning says nothing about it. You decide it once; it then holds for every image of the object. The host adds the settled content to the prompt itself and returns it as depicts."],
                    "lettering": ProductionPlanningToolContract.lettering,
                    "blankBecause": ProductionPlanningToolContract.blankBecause,
                    "blankReason": ProductionPlanningToolContract.blankReason,
                    "userQuote": ["type": "string", "minLength": 1, "description": "With depicts or blankBecause: the user's own words that say so, copied word for word."],
                    "hiddenLettering": hiddenLettering,
                    "videoSourceMediaRef": ["type": "string", "description": "Bound video source of an audio request."],
                    "videoSourceStartFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Bound start frame of the timeline span an audio request scores."],
                    "videoSourceEndFrame": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame, "description": "Bound end frame of that span."],
                    "model": ["type": "string", "description": "Target model id from list_models — limits and dialect are model-specific."],
                    "shotId": ["type": "string", "description": "REQUIRED. The id of the planned shot being rendered, or \"none\" when this prompt belongs to no shot. A shot id projects the shot's planned framing and blocking into the prompt and runs the compliance drift linter; \"none\" does neither."],
                    "steering": promptSteering(
                        description: "Video prompts of shotId \"none\" only: the camera, stated only when listed here with a recorded reason and its camera line in `camera`. Veo writes a camera line in every prompt, so a free Veo compile inside a production needs this entry. Omit it for a planned shot: its prompt states the approved action, scene, blocking and end state plus the steering its Render Review was compiled with. To steer a planned shot differently, renew its Render Review with get_render_review_inputs.",
                        cameraLine: true),
                    "rewriteOf": ["type": "string", "description": "Only after compile_prompt refused a prompt: the refusal id it returned, sent with the one rewrite. If the rewrite is still ambiguous, the host asks the user which reading is meant. There is no second rewrite."],
                ],
                required: ["intent", "model", "shotId"]
            )
        ),
        AgentTool(
            name: .getMedia,
            description: "Call before referencing any asset. Every mediaRef/reference ID in other tools comes from the IDs returned here. fileName is the user-facing original filename; content-addressed storage basenames are internal and must never be treated as titles. Also exposes generationStatus (generating | downloading | rendering | failed | none) for async-generated and -imported assets — a failed entry additionally carries an 'error' message. An asset is only usable in add_clips once its generationStatus is 'none'; if it is 'failed', report the error to the user instead of retrying blindly.",
            inputSchema: objectSchema()
        ),
        AgentTool(
            name: .inspectMedia,
            description: "Look at a media asset before referencing or editing it. Images: the image plus dimensions and EXIF. Video: sample frames plus a transcription of the audio track; a generated video also returns the observationReceipt a repeated run needs. Audio: transcription. Lottie: frames sampled evenly across the animation (over gray), plus framerate and duration — use this to verify a Lottie you wrote looks and moves right. Set coordinateGrid=true on image, video-frame, or Lottie inspection to overlay a labeled 0–1 grid without changing the asset. Its display-oriented source space and top-left origin exactly match set_clip_properties.crop: a visible box [x0, y0]–[x1, y1] maps to left=x0, top=y0, right=1−x1, bottom=1−y1. The grid is unavailable on overview storyboards because every tile has its own source space. Transcription is sentence-level segments — [text, start, end] tuples, capped at 400 — in source seconds, or project frames when clipId is set. When capped, pass the returned nextStartSeconds as startSeconds for the next page.\n\nLong media: pass overview=true for a one-image storyboard, read the segments, then re-call with startSeconds/endSeconds and coordinateGrid=true to zoom — windowed calls only transcribe that span, so they are fast.",
            inputSchema: objectSchema(
                properties: [
                    "mediaRef": ["type": "string", "description": "Asset ID from get_media."],
                    "clipId": ["type": "string", "description": "Optional. A clip referencing this mediaRef; transcript times come back as project frames for that clip (out-of-range entries dropped)."],
                    "maxFrames": ["type": "integer", "minimum": 1, "maximum": 12, "description": "Video and Lottie. Sample frame count (default 6, max 12)."],
                    "startSeconds": ["type": "number", "minimum": 0, "maximum": Double(ToolIntegerArgument.maximumFrame), "description": "Video/audio. Source-time window start; scopes frames and transcription."],
                    "endSeconds": ["type": "number", "minimum": 0, "maximum": Double(ToolIntegerArgument.maximumFrame), "description": "Video/audio. Window end (default: asset duration)."],
                    "wordTimestamps": ["type": "boolean", "description": "Video/audio. Add word-level [text, start, end] tuples (capped at 10000 — most clips return all words at once; narrow with startSeconds/endSeconds only for very long media). Use for word-boundary edits like filler-word removal."],
                    "overview": ["type": "boolean", "description": "Video only. One storyboard grid of visually distinct, timestamped moments instead of frames — far more coverage per token; few tiles means static footage. maxFrames ignored."],
                    "coordinateGrid": ["type": "boolean", "description": "Optional, default false. Overlay a labeled 0–1 grid in display-oriented source coordinates, origin top-left. Image/video/Lottie frames only; incompatible with overview."],
                ],
                required: ["mediaRef"]
            )
        ),
        AgentTool(
            name: .getTranscript,
            description: "Returns the spoken transcript of the CURRENT timeline in project frames — the post-edit caption track in one call. Unlike inspect_media (which transcribes one source asset in isolation, in source seconds), this walks every audio/video clip on the timeline, maps each word through that clip's trim/speed/position, and concatenates in timeline order. Deleted ranges are gone by construction, so after cuts this always reflects what's actually audible — no stale results, no per-clip frame math.\n\nReturns clips in timeline order, each with its words nested as compact [index, text, startFrame, endFrame] rows (the field order is given once in wordFormat) — clipId and trackIndex are stated once per clip, not repeated per word. The index is a stable, global, 0-based position in timeline order; pass it straight to remove_words to cut that word (the intuitive path for text-based editing). Words are monotonic and non-overlapping; each is attributed to one clip, so a word split across a clip seam is emitted once. Indices stay global even when scoped with clipId or paged with a window. Capped at 10000 words total; page with startFrame/endFrame using nextStartFrame. Pass clipId to scope to a single clip (\"what does this clip say?\"). Transcription runs on-device.\n\nUse for transcript-driven edits (filler-word / dead-air removal, locating a quote, take selection) and to verify what remains after cutting. To cut, prefer remove_words (give it the indices); drop to ripple_delete_ranges only for non-word-aligned spans.",
            inputSchema: objectSchema(
                properties: [
                    "startFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Only return words ending after this project frame. Use with the returned nextStartFrame to page a long timeline."],
                    "endFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Only return words starting before this project frame."],
                    "clipId": ["type": "string", "description": "Scope the transcript to a single clip — returns only what that clip says, in project frames. Answers \"what's in clip X?\" without scanning the whole timeline."],
                    "wordTimestamps": ["type": "boolean", "description": "Compatibility input accepted from inspect_media-style calls. Timeline transcripts always return word timestamps."],
                ]
            )
        ),
        AgentTool(
            name: .inspectTimeline,
            description: "See the composited timeline — what the user actually sees in the preview at a given frame: all video tracks stacked with their transforms, opacity, crop, and keyframes applied, with text and captions in the same per-clip blend pipeline. Use this to verify your edits landed (a PIP's position, a title's placement, layer order). For source-crop coordinates, use inspect_media with coordinateGrid=true: timeline frames are canvas space after crop and transform, so a canvas grid would not be the crop contract.\n\nFrames are project frames (from get_timeline). Pass a single startFrame for one composited frame; add endFrame to sample maxFrames evenly across [startFrame, endFrame) for a transition or sequence. Frames past content render black. Returns frames downscaled for token efficiency, with the frameNumbers sampled.",
            inputSchema: objectSchema(
                properties: [
                    "startFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Project frame to render (default 0). With no endFrame, a single frame is returned."],
                    "endFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Sample maxFrames evenly across [startFrame, endFrame) instead of one frame."],
                    "maxFrames": ["type": "integer", "minimum": 1, "maximum": 12, "description": "Frames to sample when endFrame is set (default 6, max 12)."],
                ]
            )
        ),
        AgentTool(
            name: .searchMedia,
            description: "Search the media library by content: what's on screen (visual) and what's said (spoken). Visual matching is semantic and on-device — phrase the query like an image caption ('a wide shot of a harbor at sunset'), not keywords; covers videos and stills. Spoken matching layers exact keywords over on-device semantic matching of transcript segments — quote the words said, or paraphrase them; transcripts are created automatically while indexing (and by inspect_media and add_captions), so coverage grows as indexing completes. The two groups rank independently and are never blended. Scores are uncalibrated — use them for ordering only.\n\nHits are source-second ranges. To place exactly that moment, multiply by fps and pass as trimStartFrame/trimEndFrame with a matching durationFrames to add_clips or set_clip_properties. Image hits have no time range.\n\nstatus reports the visual index: ready | indexing | modelNotInstalled | downloadingModel | preparing | disabled | failed. When not ready, moments may be empty or incomplete (compare indexedAssets to indexableAssets) — report that instead of concluding the footage doesn't exist, and don't poll in a loop. Spoken results work regardless of status.",
            inputSchema: objectSchema(
                properties: [
                    "query": ["type": "string", "description": "What to find. Visual: a caption-style scene description. Spoken: the words to match."],
                    "scope": ["type": "string", "enum": ["visual", "spoken", "both"], "description": "Optional. Default both."],
                    "mediaRef": ["type": "string", "description": "Optional. Restrict the search to one asset from get_media."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 50, "description": "Optional. Max hits per group (default 10, max 50)."],
                ],
                required: ["query"]
            )
        ),
        AgentTool(
            name: .addClips,
            description: "Places one or more media assets on the timeline as a single undoable action. Each entry's asset type must be compatible with its target track (video/image are interchangeable across video/image tracks; audio requires an audio track). When a video asset with audio is placed on a video track, a linked audio clip is automatically created on an audio track (an existing one if available, otherwise a new one). The whole batch is one undo step.\n\ntrackIndex is optional. Omit it on all entries and the tool auto-creates the needed tracks — one shared video track for visual entries and one shared audio track for audio entries (matches the captioning pattern in add_texts). To target existing tracks, set trackIndex on every entry. Mixing (some entries specify, others omit) is rejected — split into two calls.\n\nTracks work as layers: clips on the SAME track are sequential — if a new clip's range overlaps an existing clip on that track, the existing clip is trimmed/split/removed to make room, matching the UI's drag-onto-track overwrite behavior.",
            inputSchema: objectSchema(
                properties: [
                    "entries": [
                        "type": "array",
                        "description": "Clips to add. Each entry is validated up front; one bad entry rejects the whole call with no partial state.",
                        "items": [
                            "type": "object",
                            "additionalProperties": false,
                            "properties": [
                                "mediaRef": ["type": "string", "description": "ID of the media asset from get_media"],
                                "trackIndex": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Track index (0-based). Omit on every entry to auto-create one shared track per asset zone (video/audio)."],
                                "startFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Timeline frame position to place the clip (project frames)."],
                                "durationFrames": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame, "description": "Clip length on the timeline, in project frames."],
                                "trimStartFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Frames skipped from the START of the source media before the clip begins — a SOURCE offset, NOT a timeline position, but measured in PROJECT frames (the timeline's fps, same units as startFrame/durationFrames — never the source's own fps). 0 (default) starts at the source's first frame. Set this to trim on placement instead of a follow-up set_clip_properties call; semantics are identical to set_clip_properties."],
                                "trimEndFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Frames trimmed off the END of the source media, in PROJECT frames — same units as trimStartFrame. 0 (default) trims nothing off the end."],
                            ],
                            "required": ["mediaRef", "startFrame", "durationFrames"],
                        ],
                    ],
                ],
                required: ["entries"]
            )
        ),
        AgentTool(
            name: .insertClips,
            description: "Inserts one or more media assets at a single point and RIPPLES: every clip at or after atFrame is pushed right to open a gap, so nothing is overwritten. This is the non-destructive counterpart to add_clips (which clears the landing region, trimming/splitting/removing whatever's there). Use insert_clips to splice footage in without losing existing clips; use add_clips to fill empty space or deliberately overwrite.\n\nEntries are laid end-to-end starting at atFrame on the target track (entry[0] at atFrame, entry[1] immediately after, ...). The push equals the sum of the entries' durations and is applied to the target track, every sync-locked track, AND the audio track any auto-created linked audio lands on — so a clip and its linked audio stay aligned. As in add_clips, a video asset with audio spawns a linked audio clip. One undoable action; one bad entry rejects the whole call with no partial state.\n\ntrackIndex is required — ripple needs an existing track to push. For placement into empty space, use add_clips.",
            inputSchema: objectSchema(
                properties: [
                    "trackIndex": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Track index (0-based, from get_timeline) to insert into and ripple."],
                    "atFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Timeline frame (project frames) where insertion begins. Every clip at or after this frame on rippled tracks shifts right by the total inserted duration."],
                    "entries": [
                        "type": "array",
                        "description": "Clips to insert, placed sequentially from atFrame. Validated up front; one bad entry rejects the whole call.",
                        "items": [
                            "type": "object",
                            "additionalProperties": false,
                            "properties": [
                                "mediaRef": ["type": "string", "description": "ID of the media asset from get_media."],
                                "durationFrames": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Timeline length in project frames. Omit to use the asset's full source duration."],
                                "trimStartFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Frames skipped from the START of the source media — a SOURCE offset in PROJECT frames (same units as atFrame/durationFrames, never the source's own fps). 0 (default) starts at the source's first frame."],
                                "trimEndFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Frames trimmed off the END of the source media, in PROJECT frames. 0 (default) trims nothing."],
                            ],
                            "required": ["mediaRef"],
                        ],
                    ],
                ],
                required: ["trackIndex", "atFrame", "entries"]
            )
        ),
        AgentTool(
            name: .removeClips,
            description: "Removes one or more clips by ID as a single undoable action. Any clip that belongs to a link group (e.g. a video with its paired audio) takes its whole group with it, matching the UI's linked-delete behavior.",
            inputSchema: objectSchema(
                properties: [
                    "clipIds": [
                        "type": "array",
                        "description": "Clip IDs to remove.",
                        "items": ["type": "string"],
                    ],
                ],
                required: ["clipIds"]
            )
        ),
        AgentTool(
            name: .removeTracks,
            description: "Removes whole tracks and every clip on them in one undoable action. Linked partners on OTHER tracks are not removed. Remaining track indexes shift down after removal.",
            inputSchema: objectSchema(
                properties: [
                    "trackIndexes": [
                        "type": "array",
                        "items": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame],
                        "description": "Track indexes (0-based, from get_timeline) to remove.",
                    ],
                ],
                required: ["trackIndexes"]
            )
        ),
        AgentTool(
            name: .reorderTrack,
            description: "Moves one track to a new 0-based timeline index in one undoable action. Use its stable trackId from get_timeline. Visual tracks remain in the visual Z-order zone and audio tracks remain in the audio routing zone, so an out-of-zone destination is clamped to the nearest valid index. The track's ID, role, clips, flags, and selection stay intact.",
            inputSchema: objectSchema(
                properties: [
                    "trackId": ["type": "string", "description": "Stable track ID from get_timeline"],
                    "toIndex": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Requested destination index"],
                ],
                required: ["trackId", "toIndex"]
            )
        ),
        AgentTool(
            name: .moveClips,
            description: "Moves one or more clips to a new track and/or frame position. Single undoable action. Each move specifies the clip ID and at least one of toTrack (must be compatible with the clip's media type) and toFrame. Overlap on the destination is resolved as in add_clips (existing clips on the destination track are trimmed/split/removed). Linked partners follow the named clip: startFrame propagates as a delta to preserve l-cut / j-cut offsets; tracks stay with the named clip.",
            inputSchema: objectSchema(
                properties: [
                    "moves": [
                        "type": "array",
                        "description": "Per-clip move requests. At least one of toTrack or toFrame is required per entry.",
                        "items": [
                            "type": "object",
                            "additionalProperties": false,
                            "properties": [
                                "clipId": ["type": "string", "description": "The clip ID to move."],
                                "toTrack": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Destination track index (0-based). Omit to keep the clip on its current track."],
                                "toFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Destination start frame. Omit to keep the clip at its current start."],
                            ],
                            "required": ["clipId"],
                        ],
                    ],
                ],
                required: ["moves"]
            )
        ),
        AgentTool(
            name: .setClipProperties,
            description: "Apply the same property values to one or more clips in a single undoable action. Pass any combination of durationFrames, trimStartFrame, trimEndFrame, speed, volume, opacity, blendMode, transform, crop, or — for text clips only — content, fontName, fontSize, color, alignment. All values are validated for every target before any clip changes. All values are applied to every clip in clipIds; for per-clip differences, make separate calls. trimStartFrame/trimEndFrame are offsets from the source media, not the timeline. speed 1.0 is normal, <1.0 slows (clip gets longer on the timeline), >1.0 speeds up. volume and opacity are 0.0–1.0. transform uses 0–1 normalized canvas coords, partial merge (pass only centerY to reposition vertically); flipHorizontal/flipVertical mirror the clip across the corresponding axis (including text clips). crop is a partial set of 0–1 edge insets in the display-oriented source frame, origin top-left, before effects and transform. Omitted crop edges keep the effective animated crop at the current playhead, clamped separately to each target clip's first or last frame when the playhead is outside it; all zeros restore the full source. At least 5% must remain visible on each axis. Crop does not change the project/canvas aspect, transform box, position, rotation, or flips; its visible pixel aspect is sourceAspect × visibleWidth ÷ visibleHeight. A static crop clears crop keyframes; use set_keyframes for animated crop. When a text clip's content or font changes without an explicit transform, the bounding box auto-refits. Text-only fields with any non-text clip in clipIds are rejected; crop accepts only video, image, and Lottie clips. blendMode accepts the closed v1 enum for visual clips (video, image, Lottie, text); any nonvisual target rejects the entire call. Normal is the default; omitting blendMode leaves it unchanged. Blend changes preserve opacity keyframes.\n\nFor moves and start-frame changes, use move_clips. For animated values (keyframes), use set_keyframes — setting volume, opacity, or crop here clears any existing keyframe track on that property.\n\nTiming changes (durationFrames, trimStartFrame, trimEndFrame, speed) on a linked clip carry over to its linked partner so audio/video stay in sync — same as the timeline UI. Per-clip fields (volume, opacity, blendMode, transform, crop, text*) don't propagate. trim and speed are skipped for text partners.",
            inputSchema: objectSchema(
                properties: [
                    "clipIds": [
                        "type": "array",
                        "minItems": 1,
                        "description": "Clip IDs to update. The property values below apply to every clip in this list.",
                        "items": ["type": "string"],
                    ],
                    "durationFrames": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame, "description": "New duration in frames."],
                    "trimStartFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "SOURCE-media offset, NOT a timeline frame: frames trimmed off the start of the source — measured in PROJECT frames (the timeline's fps, same units as startFrame/durationFrames; never the source's own fps). To turn a get_transcript project frame P into this clip's source offset, use trimStartFrame + (P − startFrame) × speed; setting trimStartFrame to that value makes the clip begin at P's source content."],
                    "trimEndFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "SOURCE-media offset, NOT a timeline frame: frames trimmed off the end of the source, in PROJECT frames. Maps the same way as trimStartFrame via startFrame/speed."],
                    "speed": ["type": "number", "exclusiveMinimum": 0, "maximum": Double(ToolIntegerArgument.maximumFrame), "description": "Playback speed multiplier (default 1.0). >1 speeds up, <1 slows down. The clip's timeline length is rescaled to keep the same source content (2x speed → half the frames), unless you also pass durationFrames to set the length explicitly."],
                    "volume": ["type": "number", "minimum": 0, "maximum": 1, "description": "Volume 0.0-1.0. Clears any existing volume keyframes."],
                    "opacity": ["type": "number", "minimum": 0, "maximum": 1, "description": "Opacity 0.0-1.0. Clears any existing opacity keyframes."],
                    "blendMode": ["type": "string", "enum": ClipBlendMode.allCases.map(\.rawValue), "description": "Per-clip compositing mode (v1). Applies to video, image, Lottie and text clips; all nonvisual targets are rejected. Omission preserves the current mode; normal is the default. Opacity and fades control the blend strength. Does not propagate to linked clips."],
                    "transform": [
                        "type": "object",
                        "additionalProperties": false,
                        "description": "Partial transform. Any combination of centerX, centerY, width, height, flipHorizontal, flipVertical; omitted fields keep their current value.",
                        "properties": [
                            "centerX": ["type": "number"],
                            "centerY": ["type": "number"],
                            "width": ["type": "number"],
                            "height": ["type": "number"],
                            "flipHorizontal": ["type": "boolean", "description": "Mirror across the vertical axis."],
                            "flipVertical": ["type": "boolean", "description": "Mirror across the horizontal axis."],
                        ],
                    ],
                    "crop": objectSchema(
                        properties: [
                            "left": ["type": "number", "minimum": 0, "maximum": 1, "description": "Inset from the display-oriented source left edge."],
                            "top": ["type": "number", "minimum": 0, "maximum": 1, "description": "Inset from the display-oriented source top edge."],
                            "right": ["type": "number", "minimum": 0, "maximum": 1, "description": "Inset from the display-oriented source right edge."],
                            "bottom": ["type": "number", "minimum": 0, "maximum": 1, "description": "Inset from the display-oriented source bottom edge."],
                        ]
                    ).merging([
                        "minProperties": 1,
                        "description": "Partial static source crop. Omitted edges retain the effective crop at the playhead, clamped into each target clip. Each axis must retain at least 0.05. Clears crop keyframes."
                    ]) { _, new in new },
                    "content": ["type": "string", "description": "Text clips only. New text content."],
                    "fontName": ["type": "string", "description": "Text clips only. Font PostScript or family name."],
                    "fontSize": ["type": "number", "description": "Text clips only. Font size in canvas points."],
                    "color": ["type": "string", "description": "Text clips only. Hex '#RRGGBB' or '#RRGGBBAA'."],
                    "alignment": ["type": "string", "enum": ["left", "center", "right"], "description": "Text clips only."],
                ],
                required: ["clipIds"]
            )
        ),
        AgentTool(
            name: .setKeyframes,
            description: "Set animated keyframes on one property of one clip. Replaces the existing keyframe track for that property (pass an empty array to clear). Frames are CLIP-RELATIVE offsets (0 = first frame of the clip), so keyframes follow the clip when it moves. Rows are sorted by frame internally and the LAST row for any duplicate frame wins. Values must be finite numbers. Each row is `[frame, ...values, interp?]` where interp ∈ {linear, hold, smooth} (default smooth).\n\nProperties and their value layouts:\n  • volume `[frame, value]` — value 0.0–1.0\n  • opacity `[frame, value]` — value 0.0–1.0\n  • rotation `[frame, degrees]` — clockwise degrees\n  • position `[frame, topLeftX, topLeftY]` — TOP-LEFT corner in 0–1 normalized canvas coords. NOT the center. (Default static transform centers a full-canvas clip, so top-left of the static is (0, 0); a centered half-size clip has top-left (0.25, 0.25).)\n  • scale `[frame, width, height]` — clip's normalized width and height in 0–1 canvas coords (1.0 = fills the canvas axis). NOT a scale factor.\n  • crop `[frame, top, right, bottom, left]` — animated insets in the same display-oriented source space as set_clip_properties.crop and inspect_media coordinateGrid; each axis must retain at least 0.05.\n\nMotion keyframes (position/scale/rotation) override the static `transform` value when active. Crop is evaluated independently first, then the resulting source pixels use that frame's transform.",
            inputSchema: objectSchema(
                properties: [
                    "clipId": ["type": "string", "description": "The clip ID."],
                    "property": [
                        "type": "string",
                        "enum": ["volume", "opacity", "rotation", "position", "scale", "crop"],
                        "description": "Which property's keyframe track to set.",
                    ],
                    "keyframes": [
                        "type": "array",
                        "description": "Replacement keyframe rows. Empty array clears the track. Row shape depends on property — see tool description.",
                        "items": [
                            "type": "array",
                            "minItems": 2,
                            "maxItems": 6,
                            "items": [
                                "anyOf": [
                                    ["type": "number"] as [String: Any],
                                    [
                                        "type": "string",
                                        "enum": ["linear", "hold", "smooth"],
                                    ] as [String: Any],
                                ],
                            ],
                        ],
                    ],
                ],
                required: ["clipId", "property", "keyframes"]
            )
        ),
        AgentTool(
            name: .splitClip,
            description: "Splits a clip into two at atFrame. The frame must be strictly between the clip's start and end — use get_timeline to confirm the range.",
            inputSchema: objectSchema(
                properties: [
                    "clipId": ["type": "string", "description": "The clip ID to split"],
                    "atFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Frame position to split at (must be between clip start and end)"],
                ],
                required: ["clipId", "atFrame"]
            )
        ),
        AgentTool(
            name: .rippleTrim,
            description: "Ripple-trims one edge of a clip and shifts later clips in the same undoable operation. deltaFrames is the pointer-style edge movement: positive moves the edge later and negative moves it earlier. Linked clips follow by default, sync-locked tracks stay aligned, and markers ripple with the edit. Source handles and the one-frame minimum are enforced.",
            inputSchema: objectSchema(
                properties: [
                    "clipId": ["type": "string", "description": "The clip whose edge anchors the trim"],
                    "edge": ["type": "string", "enum": ["left", "right"]],
                    "deltaFrames": ["type": "integer", "minimum": -ToolIntegerArgument.maximumFrame, "maximum": ToolIntegerArgument.maximumFrame, "description": "Signed timeline-frame movement of the chosen edge; must not be zero"],
                    "includeLinked": ["type": "boolean", "description": "Trim linked partners together (default true)"],
                ],
                required: ["clipId", "edge", "deltaFrames"]
            )
        ),
        AgentTool(
            name: .slipClip,
            description: "Shifts the source in/out range inside a clip without changing its timeline start, duration, transitions, or keyframes. Positive deltaFrames reveals earlier source material; negative values reveal later material. Linked audio/video partners follow by default, and the shared edit clamps exactly to the tightest source handle.",
            inputSchema: objectSchema(
                properties: [
                    "clipId": ["type": "string", "description": "The clip whose source range should shift"],
                    "deltaFrames": ["type": "integer", "minimum": -ToolIntegerArgument.maximumFrame, "maximum": ToolIntegerArgument.maximumFrame, "description": "Signed timeline-frame source shift; must not be zero"],
                    "includeLinked": ["type": "boolean", "description": "Slip eligible linked partners together (default true)"],
                ],
                required: ["clipId", "deltaFrames"]
            )
        ),
        AgentTool(
            name: .rippleDeleteRanges,
            description: "Cuts one or more ranges out and closes the gaps in one undoable action — the fast path for filler-word/dead-air removal. Replaces hand-cranked split_clip → split_clip → remove_clips → move_clips loops: pass every range at once.\n\nTwo modes — pass exactly one of clipId or trackIndex:\n• trackIndex (preferred for transcript-driven cuts): ranges are PROJECT frames and may span any number of clips on that track. get_transcript returns a clips array with nested words in project frames — collect every cut across the whole timeline and pass them in ONE call, no per-clip splitting and no re-reading the timeline between cuts. units must be 'frames'.\n• clipId: ranges are cut within that single clip only, clamped to its visible span. Allows units 'seconds' (source-media seconds, e.g. inspect_media WITHOUT a clipId or search_media hits); 'frames' = project frames. Use when you already have one clip's per-word timestamps.\n\nOverlapping ranges merge. Linked audio/video partners of every touched clip are cut on the same span so A/V stays in sync. Remaining clips shift left to close every gap; sync-locked tracks shift along to preserve alignment (their content isn't cut). Refuses without changing anything if a sync-locked track can't absorb the shift (e.g. it would move past frame 0). Returns the anchor track's post-cut layout (clip ids/frames) so you don't need to re-read.",
            inputSchema: objectSchema(
                properties: [
                    "trackIndex": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Cut project-frame ranges spanning every clip they cross on this track, in one call. From get_transcript's clips array. Mutually exclusive with clipId; requires units 'frames'."],
                    "clipId": ["type": "string", "description": "Cut ranges within this single clip only, clamped to its visible span. Mutually exclusive with trackIndex."],
                    "ranges": [
                        "type": "array",
                        "description": "Ranges to remove, each a [start, end] pair (end > start). In the unit given by 'units'.",
                        "items": ["type": "array", "items": ["type": "number", "minimum": 0, "maximum": Double(ToolIntegerArgument.maximumFrame)], "minItems": 2, "maxItems": 2],
                    ],
                    "units": ["type": "string", "enum": ["seconds", "frames"], "description": "Interpretation of range values. 'frames' (default) = project/timeline frames, matching get_transcript and inspect_media-with-clipId. 'seconds' = source-media seconds (clipId mode only)."],
                ],
                required: ["ranges"]
            )
        ),
        AgentTool(
            name: .removeWords,
            description: "Cut speech by the word, Descript-style — the primary tool for text-based editing (filler words, flubbed sentences, dropped retakes, tightening a ramble). You name WHICH words to remove by their get_transcript index; this resolves them to frames, removes the surrounding pause so survivors don't end up double-spaced, merges adjacent removals, cuts linked A/V partners, and closes the gaps. You never deal in frame numbers — that's the whole point versus ripple_delete_ranges.\n\nWorkflow: call get_transcript, read it as prose, then pass the indices of the words to drop. Words across multiple clips on ONE track are handled in a single undoable action, and any linked A/V partner (e.g. the video paired with this audio) is cut automatically. Edit one track at a time: if your indices span multiple unlinked tracks (e.g. two separate mics), the call is refused — cut each track in its own call, or link the tracks into one unit first. After it runs, indices have shifted — re-read get_transcript before another remove_words.\n\nWhen to use which: remove_words for anything you can point at in the transcript; ripple_delete_ranges only for spans that aren't word-aligned (e.g. a visual-only dead-air gap). Verify reworded retakes and sub-frame seam fragments against the word list, not a summary.",
            inputSchema: objectSchema(
                properties: [
                    "words": [
                        "type": "array",
                        "description": "Words to remove, by their get_transcript index. Each element is either a single index (e.g. 42) or an inclusive [startIndex, endIndex] span (e.g. [12, 18] removes words 12 through 18). Mix freely: [3, [12, 18], 40]. Indices come from the current get_transcript; re-read after any edit.",
                        "items": [
                            "anyOf": [
                                [
                                    "type": "integer",
                                    "minimum": 0,
                                    "maximum": ToolIntegerArgument.maximumFrame,
                                ] as [String: Any],
                                [
                                    "type": "array",
                                    "items": [
                                        "type": "integer",
                                        "minimum": 0,
                                        "maximum": ToolIntegerArgument.maximumFrame,
                                    ],
                                    "minItems": 2,
                                    "maxItems": 2,
                                ] as [String: Any],
                            ],
                        ],
                    ],
                    "cutAggressiveness": [
                        "type": "string",
                        "enum": ["tight", "balanced", "loose"],
                        "description": "How much silence to leave between the words on either side of a cut. 'tight' butts them close (snappy, can feel clipped), 'balanced' (default) keeps a natural beat, 'loose' leaves more breathing room. The removed words' own frames always go regardless.",
                    ],
                ],
                required: ["words"]
            )
        ),
        AgentTool(
            name: .syncAudio,
            description: "Align one or more clips to a reference for dual-system sound or multicam. auto uses compatible embedded source timecode first, then multi-anchor audio matching; QuickTime capture dates narrow the audio search but never move a clip without audio confirmation. Audio matching checks several non-silent regions, estimates clock drift, and refuses weak or ambiguous repeated matches. Force one method with mode. Returns method, offsetFrames, confidence, reason, anchor counts, and drift per target. All accepted moves form one undoable timeline action; if a target would start before frame 0, the synchronized group shifts right together.",
            inputSchema: objectSchema(
                properties: [
                    "referenceClipId": ["type": "string", "description": "Clip the others align to. It moves only when the synchronized group must shift right to stay at or after frame 0."],
                    "targetClipId": ["type": "string", "description": "Single clip to align. Use targetClipIds for several."],
                    "targetClipIds": ["type": "array", "items": ["type": "string"], "description": "Clips to align with the reference."],
                    "mode": [
                        "type": "string",
                        "enum": ["auto", "audio", "timecode"],
                        "description": "auto (default), audio, or timecode. auto prefers compatible source timecode and falls back to audio.",
                    ],
                    "searchWindowSeconds": ["type": "number", "exclusiveMinimum": 0, "maximum": 3600, "description": "Max ± audio offset to search in seconds (default 30), centered on the current placement and separately on capture-date evidence when available."],
                    "minConfidence": ["type": "number", "minimum": 0, "maximum": 1, "description": "Minimum audio confidence 0–1 (default 0.7)."],

                ],
                required: ["referenceClipId"]
            )
        ),
        AgentTool(
            name: .undo,
            description: "Reverts the assistant's most recent timeline edit (a cut, move, trim, split, or clip/text/caption add) as one step. The recovery path when an edit went too far — e.g. a ripple_delete_ranges removed more than intended. Verify a cut first (get_transcript reflects the post-cut audio), then undo if it overshot, then retry with corrected ranges.\n\nUndoes only edits the assistant made this session, most-recent-first — it never touches the user's own manual edits, and refuses if the latest change wasn't the assistant's. After undoing, the timeline is restored to its state before that edit; the ids/frames the edit returned are no longer valid, so re-read with get_timeline or get_transcript if you'll edit again. Takes no arguments.",
            inputSchema: objectSchema()
        ),
        AgentTool(
            name: .addTexts,
            description: "Adds one or more text clips (titles, captions, lower-thirds) in a single undoable action. Text renders as an overlay on top of visual media. Transform uses 0–1 normalized canvas coords: (0.5,0.5) is center, (0.5,0.1) top-center, (0.5,0.9) bottom-center. Omit transform to center + auto-fit. Pass only centerX/centerY to reposition with auto-fit size (common for lower-thirds). Pass all four fields to override the box entirely. Colors are hex '#RRGGBB' or '#RRGGBBAA'.\n\ntrackIndex is optional. Omit it on all entries and the tool auto-creates one new video track at the top and places all text clips there — the common case for captions. To target existing tracks, set trackIndex on every entry (audio tracks rejected). Mixing (some entries specify, others omit) is rejected — split into two calls.\n\nTracks work as layers: clips on the SAME track are sequential — if a new clip's range overlaps an existing (or earlier-batch) clip on that track, the existing clip is trimmed/split/removed to make room, matching the UI's drag-onto-track overwrite behavior. To show multiple text clips at the same time (stacked titles, simultaneous labels), put each on a DIFFERENT trackIndex so they layer instead of trimming each other.\n\nFor captioning spoken audio, prefer add_captions — it transcribes and places styled caption clips in one call. Use add_texts only for bespoke text (titles, lower-thirds) or captioning a custom range by hand. Unknown fields are rejected.",
            inputSchema: objectSchema(
                properties: [
                    "entries": [
                        "type": "array",
                        "description": "Text clips to add. Each entry is independent.",
                        "items": [
                            "type": "object",
                            "additionalProperties": false,
                            "properties": [
                                "trackIndex": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional. Track index (0-based) for an existing non-audio track. Omit on every entry to auto-create one new track for the batch."],
                                "startFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Frame position to place the clip"],
                                "durationFrames": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame, "description": "Duration in frames (>= 1)"],
                                "content": ["type": "string", "description": "Text to display. Supports \\n for line breaks."],
                                "transform": [
                                    "type": "object",
                                    "additionalProperties": false,
                                    "description": "Optional position/size. Omit for center + auto-fit. Pass centerX+centerY only for a specific position with auto-fit size. Pass all four for full override.",
                                    "properties": [
                                        "centerX": ["type": "number", "description": "Horizontal center 0–1 (0=left edge, 1=right edge)"],
                                        "centerY": ["type": "number", "description": "Vertical center 0–1 (0=top, 1=bottom)"],
                                        "width": ["type": "number", "description": "Width 0–1 (optional; omit for auto-fit)"],
                                        "height": ["type": "number", "description": "Height 0–1 (optional; omit for auto-fit)"],
                                    ],
                                ],
                                "fontName": ["type": "string", "description": "Font PostScript or family name, e.g. 'Helvetica-Bold', 'Georgia-Bold'. Default 'Helvetica-Bold'. Falls back to bold system font if not found."],
                                "fontSize": ["type": "number", "description": "Font size in canvas points (default 96). On a 1080p canvas ~50 is a caption, ~120 is a title."],
                                "color": ["type": "string", "description": "Hex '#RRGGBB' or '#RRGGBBAA' (default '#FFFFFF')"],
                                "alignment": ["type": "string", "enum": ["left", "center", "right"], "description": "Text alignment (default 'center')"],
                            ],
                            "required": ["startFrame", "durationFrames", "content"],
                        ],
                    ],
                ],
                required: ["entries"]
            )
        ),
        AgentTool(
            name: .addCaptions,
            description: "Auto-caption spoken audio or import an SRT/WebVTT asset as editable caption clips. For a caption asset, pass only subtitleMediaRef; its plain text, authored timing, language provenance, and overlaps are preserved without transcription. Otherwise omit clipIds to auto-pick the track with the most speech or pass clipIds for specific clips.",
            inputSchema: objectSchema(
                properties: [
                    "subtitleMediaRef": ["type": "string", "description": "Optional caption asset id from import_media. Mutually exclusive with every other parameter."],
                    "clipIds": ["type": "array", "items": ["type": "string"], "description": "Optional. Audio/video clips to caption. Omit to auto-detect the primary spoken track."],
                    "language": ["type": "string", "description": "Optional BCP-47 language of the speech (e.g. 'es', 'ja', 'en-GB'). Defaults to the system language — set this when the footage is in another language, or transcription will be garbage."],
                    "fontName": ["type": "string", "description": "Optional font PostScript or family name (default 'Helvetica-Bold'). Falls back to bold system font if not found."],
                    "fontSize": ["type": "number", "description": "Optional font size in canvas points (default 48)."],
                    "color": ["type": "string", "description": "Optional hex '#RRGGBB' or '#RRGGBBAA' (default white)."],
                    "centerX": ["type": "number", "description": "Optional horizontal center 0–1 (default 0.5)."],
                    "centerY": ["type": "number", "description": "Optional vertical center 0–1 (default 0.9, near the bottom)."],
                    "textCase": ["type": "string", "enum": ["auto", "upper", "lower"], "description": "Optional letter case (default auto)."],
                    "censorProfanity": ["type": "boolean", "description": "Optional. Mask profanity (default false)."],
                ]
            )
        ),
        AgentTool(
            name: .exportProject,
            description: "Queues an export from the current project using the same host queue as the Export dialog. mode defaults to video. video renders H.264, H.265, ProRes, or HEVC Main10 HDR (HLG) and records delivery/QC provenance, including BT.2020 HLG conversion and HDR QC when selected; xml writes Premiere-compatible XMEML; fcpxml writes versioned Final Cut Pro XML with validation, warnings, transactional output, and byte provenance; nexgen writes a self-contained .nexgen project package. Use one stable UUID requestID when retrying the same tool call after a reconnect; the host joins that exact job and rejects changed inputs under the same ID. Omit outputPath to write a unique file to ~/Downloads. Existing direct outputPath files are overwritten only if they remain unchanged from enqueue; pass overwrite=false to refuse immediately. video returns after enqueue. xml, fcpxml, and nexgen wait for their queued job.",

            inputSchema: objectSchema(
                properties: [
                    "mode": ["type": "string", "enum": ["video", "xml", "fcpxml", "nexgen"], "description": "Optional. Default video."],
                    "codec": ["type": "string", "enum": ["H.264", "H.265", "ProRes", "HEVC Main10 HDR (HLG)"], "description": "Video mode only. Optional. Default H.264."],

                    "resolution": ["type": "string", "enum": ["720p", "1080p", "2K", "4K", "Match Timeline"], "description": "Video mode only. Optional. Default Match Timeline."],
                    "version": ["type": "string", "enum": ["1.10", "1.11", "1.12", "1.13", "1.14"], "description": "FCPXML mode only. Optional. Default 1.10 for broad compatibility."],
                    "target": ["type": "string", "enum": ["final-cut-pro", "resolve"], "description": "FCPXML mode only. Optional. Default final-cut-pro."],
                    "outputPath": ["type": "string", "description": "Optional. Absolute destination path. If omitted, a unique project-named file is written to ~/Downloads. If no extension is provided, the mode's extension is appended."],
                    "overwrite": ["type": "boolean", "description": "Optional. Default true, matching the UI save flow. false refuses when outputPath already exists."],
                    "requestID": ["type": "string", "format": "uuid", "description": "Optional stable job UUID. Reuse only to join the exact same export after reconnect."],
                ]
            )
        ),
        AgentTool(
            name: .generateVideo,
            description: "Generates an AI video and returns only after the provider result is imported and usable in add_clips, or returns the provider failure. Costs real money and is not undoable. PROMPT GATE: prompt, compileToken, and shotId must be passed unchanged from compile_prompt. A shot-bound token cannot be reused for another shot or project. Raw prompts work only for shotId=none when the user enabled the pro setting. In Render a video without a shot is a free test: the user confirms each one, and it stays a library item.",
            inputSchema: objectSchema(
                properties: [
                    "compileToken": ["type": "string", "description": "Token from compile_prompt proving 'prompt' is the compiled prompt. Required unless rawPrompt=true."],
                    "rawPrompt": ["type": "boolean", "description": "Pro escape hatch: send the prompt uncompiled. Only works when the user enabled Raw prompts in Settings."],
                    "prompt": ["type": "string", "description": "Text description of the video to generate"],
                    "shotId": ["type": "string", "description": "The exact shotId returned by compile_prompt, including the literal 'none' for free generation. For a planned shot the host takes every media reference, the duration, aspect ratio and resolution from the reviewed plan: omit them; a differing value is refused."],
                    "name": ["type": "string", "description": "Display name for the asset in the media library. Defaults to first 30 chars of prompt."],
                    "model": ["type": "string", "description": "Model ID (e.g. 'veo3.1-fast'). Use list_models to see options. Defaults to the user's This Time Only choice for the request's use case in this chat, else the project's preferred model for it, then the first model of that setup; name the model you picked by fit from list_models. The inputs name the use case (text, start frame, first and last frame, references, source video); whether a source video is edited or extended follows the model the prompt was compiled for."],
                    "duration": [
                        "anyOf": [
                            ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame] as [String: Any],
                            ["type": "string", "enum": ["auto"]] as [String: Any],
                        ],
                        "description": "Duration in seconds, or 'auto' when list_models reports supportsAuto. Valid seconds and ranges depend on model. Omit it for a planned shot: the host orders the length from the Shot List.",
                    ],
                    "aspectRatio": ["type": "string", "description": "Aspect ratio (e.g. '16:9', '9:16', '1:1')"],
                    "resolution": ["type": "string", "description": "Resolution (e.g. '720p', '1080p', '4k'). Omit it for a planned shot: the host orders the one of the Shot List or the Brief."],
                    "startFrameMediaRef": ["type": "string", "description": "Media asset ID to use as the first frame (image-to-video)"],
                    "endFrameMediaRef": ["type": "string", "description": "Media asset ID to use as the last frame, together with startFrameMediaRef (supported by some models)"],
                    "sourceVideoMediaRef": ["type": "string", "description": "Media asset ID of a source video."],
                    "sourceClipId": ["type": "string", "description": "Optional. Clip id (from get_timeline) referencing sourceVideoMediaRef. When set and the clip is trimmed, only the clip's visible range is sent to the model, not the full source — matches the UI's 'Use trimmed portion only'."],
                    "referenceImageMediaRefs": ["type": "array", "items": ["type": "string"], "description": "Media asset IDs of image references. See the selected runnable offering in list_models for its exact maxReferenceImages and input mode."],
                    "referenceVideoMediaRefs": ["type": "array", "items": ["type": "string"], "description": "Media asset IDs of video references. See the selected runnable offering in list_models for its exact maximum and combined-duration limit."],
                    "referenceAudioMediaRefs": ["type": "array", "items": ["type": "string"], "description": "Media asset IDs of audio references. See the selected runnable offering in list_models for its exact maximum and combined-duration limit."],
                    "folderId": ["type": "string", "description": "Optional. Folder id (from list_folders or create_folder) to place the result in. Omit for the project root."],
                    "draftTakeId": ["type": "string", "description": "Optional, final phase only. The draft_take_id that get_render_manifest reports under production_take draft_to_final: renders that approved draft roll as its final (Draft→Final) at a final resolution. Prompt, references, duration and aspect ratio must equal the draft's. Omit for every other generation."],
                    "retake": retakeSchema,
                ],
                required: ["prompt", "shotId"]
            )
        ),
        AgentTool(
            name: .generateImage,
            description: "Generates an AI image and returns only after the provider result is imported, including the completed image for inspection, or returns the provider failure. Costs real money and is not undoable. PROMPT GATE: pass compiledPrompt as prompt, compileToken, and shotId unchanged from compile_prompt, or from compile_storyboard_sketch for a Storyboard v2 moment. Storyboard generation also requires that exact request's storyboardCompileReceipt, the same compiled model, and numImages=1. A shot-bound token cannot be reused for another shot or project. For a format-pack Frames shot, the host derives and submits the complete ordered semantic reference plan for the selected model; omit referenceMediaRefs and referenceProjectPaths. Raw prompts work only for shotId=none through the explicit pro escape hatch. In Frames and Render an image without a shot is a free test: the user confirms each one, and it stays a library item. expected is required for every image except Storyboard sketches and planned Frames. In Production Design, also name the look the image sets (look). In References, also name the approved Shot Planning obligation the image fulfils (referenceShotID, obligationID, referenceSubject); an image that fulfils none is refused, except a look image that sends an approved Production Design image along.",
            inputSchema: objectSchema(
                properties: [
                    "expected": ["type": "string", "minLength": 1, "maxLength": StoryImageRequestInput.maximumExpectedLength, "description": "One sentence in the interface language that the user reads and the result is checked against: the object, what is on it if it has writing or a picture, from where it is seen, and the plain background when it stands on one. The host adds the planned lettering itself. Use the subject name of referenceSubject."],
                    "referenceShotID": ["type": "string", "minLength": 1, "description": "References: the planned shot whose obligation this image fulfils. shotId stays 'none'."],
                    "obligationID": ["type": "string", "minLength": 1, "description": "References: the approved obligation of that shot, including those the host derived with IDs starting continuity."],
                    "hiddenLettering": hiddenLettering,
                    "referenceSubject": objectSchema(properties: [
                        "kind": ["type": "string", "enum": StoryImageRequestInput.Kind.allCases.map(\.rawValue)],
                        "name": ["type": "string", "minLength": 1, "maxLength": 160, "description": "The subject as Shot Planning names it, its Bible name, or the Script word given for it in scriptNames."],
                        "view": ["type": "string", "minLength": 1, "maxLength": 80, "description": "The one view, crop or panorama this image shows."],
                        "stateID": ["type": "string", "minLength": 1, "description": "Required for a state obligation: the exact entity ID of that state."],
                    ], required: ["kind", "name", "view"]),
                    "look": ["type": "string", "minLength": 1, "maxLength": StoryImageRequestInput.maximumLookLength, "description": "Production Design only, required there: the short name of the look this image sets, for example Night street light. The name only labels the image for the user."],
                    "compileToken": ["type": "string", "description": "Unchanged token from compile_prompt or, for Storyboard v2, compile_storyboard_sketch proving 'prompt' is the compiled prompt. Required unless rawPrompt=true."],
                    "rawPrompt": ["type": "boolean", "description": "Pro escape hatch: send the prompt uncompiled. Only works when the user enabled Raw prompts in Settings."],
                    "prompt": ["type": "string", "description": "Unchanged compiledPrompt returned by compile_prompt or compile_storyboard_sketch."],
                    "shotId": ["type": "string", "description": "The exact shotId returned by compile_prompt or compile_storyboard_sketch, including the literal 'none' for free generation and Storyboard v2 sketches."],
                    "name": ["type": "string", "description": "Display name for the asset in the media library. Defaults to first 30 chars of prompt."],
                    "model": ["type": "string", "description": "Model ID (e.g. 'nano-banana-pro'). Use list_models to see options. Defaults to the user's This Time Only choice for the request's use case (generation, editing with references or inpainting with a mask) in this chat, else the project's preferred model for it, then the first model of that setup; name the model you picked by fit from list_models."],
                    "aspectRatio": ["type": "string", "description": "Aspect ratio (e.g. '16:9', '9:16')"],
                    "resolution": ["type": "string", "description": "Resolution (e.g. '2K', '4K')"],
                    "quality": ["type": "string", "description": "Image quality (e.g. 'low', 'medium', 'high'). Only supported by some models — see list_models."],
                    "numImages": ["type": "integer", "minimum": 1, "maximum": 10, "description": "Number of outputs of a free image, up to the selected model's maxImages. A production frame is always one image."],
                    "background": ["type": "string", "description": "Background mode from list_models, such as auto, transparent, or opaque."],
                    "outputFormat": ["type": "string", "description": "Output format from list_models, such as png, jpeg, or webp."],
                    "outputCompression": ["type": "integer", "minimum": 0, "maximum": 100, "description": "JPEG/WebP compression quality when supported. Omit for PNG."],
                    "maskMediaRef": ["type": "string", "description": "Free images only. Mask asset for an edit model that reports supportsMask=true."],
                    "referenceMediaRefs": ["type": "array", "items": ["type": "string"], "description": "Media asset IDs to use as reference images for free generation. Omit for format-pack Frames shots and Storyboard sketches; the host supplies their plan."],
                    "storyboardCompileReceipt": ["type": "string", "description": "Required for every image in Shot List: this request's exact host receipt path returned by compile_storyboard_sketch. Pass its compiledPrompt as prompt, compileToken and shotId unchanged, use the same model, and set numImages=1."],
                    "referenceProjectPaths": ["type": "array", "items": ["type": "string"], "description": "Project-local image paths under pipeline/ for free or design-sheet generation. A look image in References without a look obligation needs the approved Production Design image here. In Production Design only the reference images you name here or in referenceMediaRefs are sent; when you name none, those the design draft binds, without rejected ones. Format-pack Frames shots attach their host-owned set automatically; omit this field there."],
                    "folderId": ["type": "string", "description": "Optional. Folder id (from list_folders or create_folder) to place the result in. Omit for the project root."],
                    "retake": retakeSchema,
                ],
                required: ["prompt", "shotId"]
            )
        ),
        AgentTool(
            name: .generateAudio,
            description: "Generates AI audio and returns only after the provider result is imported and usable, or returns the provider failure. Supports text-to-speech, text-to-music, and video-to-music. TTS models (elevenlabs-tts-v3, gemini-3.1-flash-tts) convert the prompt into speech and accept a 'voice'. Music models (lyria3-pro, minimax-music-v2.6, elevenlabs-music, sonilo-v1.1-video-to-music) generate tracks from a prompt; include lyrics/tempo/vocal style in the prompt for Lyria 3 Pro, pass 'lyrics' for MiniMax vocals, or set 'instrumental' true when the selected model supports it. Video-to-audio models (inputs include 'video' — see list_models, e.g. sonilo-v1.1-video-to-music, mirelo-sfx-v1.5-video-to-audio) generate audio that matches a VIDEO: provide a timeline span via videoSourceStartFrame+videoSourceEndFrame, or a video asset via videoSourceMediaRef; the prompt is then an optional style guide. PLACEMENT: a timeline span is placed automatically; media-source and plain text results land in the library for add_clips. Use list_models with type='audio' to see each model's inputs, category, and voices. Costs real money and is not undoable.",
            inputSchema: objectSchema(
                properties: [
                    "compileToken": ["type": "string", "description": "Token from compile_prompt proving 'prompt' is the compiled prompt. Required unless rawPrompt=true."],
                    "rawPrompt": ["type": "boolean", "description": "Pro escape hatch: send the prompt uncompiled. Only works when the user enabled Raw prompts in Settings."],
                    "prompt": ["type": "string", "description": "Required for TTS (the text to speak) and text-to-music (style/mood/genre; MiniMax needs ≥10 chars). For Lyria 3 Pro, include lyrics, tempo, language, and vocal style directly in the prompt. Optional style guide for video-to-music models."],
                    "shotId": ["type": "string", "description": "The exact shotId returned by compile_prompt; use the literal 'none' for audio that belongs to no pipeline shot."],
                    "name": ["type": "string", "description": "Display name for the asset in the media library. Defaults to first 30 chars of prompt."],
                    "model": ["type": "string", "description": "Model ID. Use list_models with type='audio' to see options and their 'inputs'. The use case is speech with voice, music with lyrics or instrumental, otherwise that of the model the prompt was compiled for. Defaults to the user's This Time Only choice for it in this chat, else the project's preferred model, then the first model of that setup (name the model you picked by fit from list_models); without a use case to the first audio model, so name the model."],
                    "voice": ["type": "string", "description": "TTS only. Voice preset name. list_models shows voicesSample (first 3) + voiceCount; any voice supported by the model is accepted. Defaults to the model's defaultVoice. A model without voices refuses it."],
                    "lyrics": ["type": "string", "description": "MiniMax Music only. Lyrics with optional [Verse]/[Chorus] section tags. If omitted and instrumental=false, MiniMax auto-writes lyrics from the prompt."],
                    "styleInstructions": ["type": "string", "description": "Gemini TTS only. Optional delivery instructions (e.g. 'warm and slow', 'British accent')."],
                    "voiceStability": ["type": "number", "description": "ElevenLabs TTS only, on the ElevenLabs API. A performance control, not a quality setting: lower values give a more expressive, varied delivery, higher values keep it closer to a fixed baseline. The value is the director's: set it in the direction of the performance the director wants for this character or line (voice profile, script note, or one question), name it in your crew choices and reuse it for that voice across scenes. Omit it to keep the voice's stored settings."],
                    "voiceCharacterId": ["type": "string", "description": "ElevenLabs TTS inside a project only. The Bible character who speaks this line. With voiceStability, the value (and voice) is recorded in that character's voice profile, bible/voice-profiles.v1.json; without it, the recorded stability applies, and the recorded voice when 'voice' is omitted, so the voice keeps its performance across scenes. Restate voiceStability only when the director changes the performance."],
                    "instrumental": ["type": "boolean", "description": "Music models only. true = no vocals when the selected model supports it. Defaults to false."],
                    "duration": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame, "description": "Length in seconds. ElevenLabs Music: 3–600. Sonilo text-to-music: up to 600. For a video source, defaults to the span/clip length. Ignored by TTS, MiniMax, and Lyria 3 Pro."],
                    "videoSourceStartFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Video-to-audio models only. Start frame (timeline) of a span to render and score — pair with videoSourceEndFrame. Use get_timeline for frame numbers; for the whole timeline use 0 to the timeline's end frame."],
                    "videoSourceEndFrame": ["type": "integer", "minimum": 1, "maximum": ToolIntegerArgument.maximumFrame, "description": "Video-to-audio models only. End frame (exclusive) of the span to score. Must be > videoSourceStartFrame."],
                    "videoSourceMediaRef": ["type": "string", "description": "Video-to-audio models only. Score this existing video asset instead of a timeline span. Mutually exclusive with the videoSource frames."],
                    "folderId": ["type": "string", "description": "Optional. Folder id (from list_folders or create_folder) to place the result in. Omit for the project root."],
                ],
                required: ["shotId"]
            )
        ),
        AgentTool(
            name: .upscaleMedia,
            description: "Upscales an existing video or image asset and returns only after the provider result is imported, including a completed image for inspection, or returns the provider failure. In Frames, upscaling a recorded frame candidate yields a new candidate of the same shot and role: record it with record_render and audit it. Any other upscale in Frames or Render is a free request the user confirms. Use list_models with type='upscale' to pick a model that supports the asset's type. Costs real money and is not undoable.",
            inputSchema: objectSchema(
                properties: [
                    "mediaRef": ["type": "string", "description": "ID of the video or image asset to upscale"],
                    "model": ["type": "string", "description": "Upscaler model ID from list_models. Defaults to the user's This Time Only choice in this chat, else the project's preferred upscaler, then the setup's first, when it supports the source and target; otherwise the first model that does."],
                    "targetResolution": ["type": "string", "enum": ["8K"], "description": "Optional output target. Use list_models to confirm the selected model and source dimensions support it."],
                    "sourceClipId": ["type": "string", "description": "Optional. Video clip id (from get_timeline) referencing mediaRef. When set and the clip is trimmed, only the clip's visible range is upscaled, not the full source."],
                ],
                required: ["mediaRef"]
            )
        ),
        AgentTool(
            name: .importMedia,
            description: "Imports external media into the project's library — the bridge for assets coming from other MCP servers (stock libraries, music services, web search) or local files the user already has. The project must be saved first. Every successful import is copied into the project's self-contained working media store and included in the package on Save; source files are never referenced in place. The 'source' object must set exactly one of: url (HTTPS only; max 1 GB), path (absolute local file path; may also be a directory, which is imported recursively, mirroring its subfolder structure as media folders), or bytes (base64-encoded inline data — max ~15 MB of base64 ≈ 11 MB binary; use url/path for anything larger). For url, type is inferred from the URL path's file extension unless source.mimeType is set as an override (needed for signed URLs whose path has no usable extension). For bytes, source.mimeType is required.\n\nSupported types and extensions: video (mov, mp4, m4v), audio (mp3, wav, aac, m4a, aiff, aifc, flac), image (png, jpg, jpeg, tiff, heic), caption files (srt, vtt). Caption assets are expanded into editable clips with add_captions subtitleMediaRef, not add_clips. Anything else is rejected — the caller must transcode externally.\n\nURL imports return only after the complete redirect chain, size limit, and decoded media payload have been validated and the asset is available in get_media. Path and bytes imports also finalize before returning. Costs nothing.",
            inputSchema: objectSchema(
                properties: [
                    "source": [
                        "type": "object",
                        "additionalProperties": false,
                        "description": "Exactly one of url, path, or bytes must be set. mimeType is required when bytes is set; for url it acts as a type-inference override.",
                        "properties": [
                            "url": ["type": "string", "description": "HTTPS URL. Pre-signed URLs are fine but must not expire mid-download."],
                            "path": ["type": "string", "description": "Absolute local file or directory path, readable by the NexGenVideo process. A directory is imported recursively — every openable file is pulled in and the folder structure is replicated as media folders."],
                            "bytes": ["type": "string", "description": "Base64-encoded media data. Prefer url or path for anything over ~10MB."],
                            "mimeType": ["type": "string", "description": "Required when bytes is set. Optional override for url when its path has no usable extension (e.g. signed URLs). Accepted: video/mp4, video/quicktime, audio/mpeg, audio/wav, audio/aac, audio/mp4, image/png, image/jpeg, image/tiff, image/heic, application/x-subrip, text/vtt."],
                        ],
                    ],
                    "name": ["type": "string", "description": "Display name in the library. Defaults to the filename derived from url/path, or 'Imported asset' for bytes."],
                    "folderId": ["type": "string", "description": "Optional. Folder id (from list_folders or create_folder) to place the result in. Omit for the project root."],
                ],
                required: ["source"]
            )
        ),
        AgentTool(
            name: .proposeMediaOrganization,
            description: "Prepare a native, selectable media organization plan. This does not rename or move anything. The user reviews before/after names and folders and applies only selected rows in one undoable operation. folderId scopes both source assets and destinations to that folder and descendants; omit for the whole library. Omit folderPath to keep the current folder. A provided folderPath is relative to that scope; [] explicitly moves to its root. Original files and timeline remain unchanged. Stop after preparing and wait for the user.",
            inputSchema: objectSchema(properties: [
                "folderId": ["type": "string"],
                "changes": ["type": "array", "minItems": 1, "maxItems": 500, "items": [
                    "type": "object", "additionalProperties": false,
                    "properties": ["assetId": ["type": "string"], "name": ["type": "string", "minLength": 1, "maxLength": 200],
                        "folderPath": ["type": "array", "maxItems": 12, "items": ["type": "string", "minLength": 1, "maxLength": 200]]],
                    "required": ["assetId"]]],
            ], required: ["changes"])
        ),
        AgentTool(
            name: .proposeCaptionRevision,
            description: "Prepare bounded caption changes or speech cuts for native review. Nothing changes until the user applies the proposal. kind=captions takes existing caption clipId/text changes, preserving timing/audio. kind=speech_cuts takes exact get_transcript word indices and optional cutAggressiveness, using shared linked ripple semantics and updating affected captions. If affected captions cannot be aligned exactly to the transcript, provide explicit captionChanges with their final text (empty removes that caption); other captions cannot be replaced. Show all before/after text and times. Stop after the proposal and wait for the user's native decision. Caption revision tasks cannot directly mutate the timeline.",
            inputSchema: objectSchema(properties: [
                "kind": ["type": "string", "enum": ["captions", "speech_cuts"]],
                "changes": ["type": "array", "minItems": 1, "maxItems": 500, "items": [
                    "type": "object", "additionalProperties": false,
                    "properties": ["clipId": ["type": "string", "minLength": 1], "text": ["type": "string", "maxLength": 4000]],
                    "required": ["clipId", "text"]]],
                "words": ["type": "array", "minItems": 1, "maxItems": 5000, "items": [
                    "anyOf": [["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame] as [String: Any],
                        ["type": "array", "minItems": 2, "maxItems": 2,
                         "items": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame]] as [String: Any]]]],
                "captionChanges": ["type": "array", "maxItems": 500, "items": [
                    "type": "object", "additionalProperties": false,
                    "properties": ["clipId": ["type": "string", "minLength": 1], "text": ["type": "string", "maxLength": 4000]],
                    "required": ["clipId", "text"]]],
                "cutAggressiveness": ["type": "string", "enum": ["tight", "balanced", "loose"]],
            ], required: ["kind"])
        ),
        AgentTool(
            name: .listFolders,
            description: "Lists every folder in the media panel as {id, name, parentFolderId}. Folders are nested (parentFolderId is nil for top-level). Use to find an existing folder by name before generating new media.",
            inputSchema: objectSchema()
        ),
        AgentTool(
            name: .createFolder,
            description: "Creates folders in the media panel. Pass either name/parentFolderId for one folder or entries for multiple folders, not both. Direct form returns one folder; entries returns { folders }. Undoable. Use to organize related generations (e.g. 'Hero shot variations'). Don't create folders for unrelated concepts.",
            inputSchema: objectSchema(
                properties: [
                    "name": ["type": "string", "description": "Folder name."],
                    "parentFolderId": ["type": "string", "description": "Optional parent folder id; omit for top level."],
                    "entries": [
                        "type": "array",
                        "description": "Folders to create in one undoable action.",
                        "items": [
                            "type": "object",
                            "additionalProperties": false,
                            "properties": [
                                "name": ["type": "string", "description": "Folder name."],
                                "parentFolderId": ["type": "string", "description": "Optional parent folder id; omit for top level."],
                            ],
                            "required": ["name"],
                        ],
                    ],
                ]
            )
        ),
        AgentTool(
            name: .moveToFolder,
            description: "Moves media assets to folders. Pass either assetIds/folderId for one destination or entries for multiple destinations, not both. Omit folderId to move to root. Undoable.",
            inputSchema: objectSchema(
                properties: [
                    "assetIds": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "Media asset ids to move.",
                    ],
                    "folderId": ["type": "string", "description": "Destination folder id. Omit to move to the project root."],
                    "entries": [
                        "type": "array",
                        "description": "Move operations to apply in one undoable action. Each entry can target a different folder.",
                        "items": [
                            "type": "object",
                            "additionalProperties": false,
                            "properties": [
                                "assetIds": [
                                    "type": "array",
                                    "items": ["type": "string"],
                                    "description": "Media asset ids to move.",
                                ],
                                "folderId": ["type": "string", "description": "Destination folder id. Omit to move to the project root."],
                            ],
                            "required": ["assetIds"],
                        ],
                    ],
                ]
            )
        ),
        AgentTool(
            name: .renameMedia,
            description: "Renames media assets in the library. Pass either mediaRef/name for one asset or entries for multiple assets, not both. Undoable.",
            inputSchema: objectSchema(
                properties: [
                    "mediaRef": ["type": "string", "description": "Media asset id from get_media."],
                    "name": ["type": "string", "description": "New display name."],
                    "entries": [
                        "type": "array",
                        "description": "Media assets to rename in one undoable action.",
                        "items": [
                            "type": "object",
                            "additionalProperties": false,
                            "properties": [
                                "mediaRef": ["type": "string", "description": "Media asset id from get_media."],
                                "name": ["type": "string", "description": "New display name."],
                            ],
                            "required": ["mediaRef", "name"],
                        ],
                    ],
                ]
            )
        ),
        AgentTool(
            name: .renameFolder,
            description: "Renames folders in the media panel. Pass either folderId/name for one folder or entries for multiple folders, not both. Undoable.",
            inputSchema: objectSchema(
                properties: [
                    "folderId": ["type": "string", "description": "Folder id from list_folders."],
                    "name": ["type": "string", "description": "New folder name."],
                    "entries": [
                        "type": "array",
                        "description": "Folders to rename in one undoable action.",
                        "items": [
                            "type": "object",
                            "additionalProperties": false,
                            "properties": [
                                "folderId": ["type": "string", "description": "Folder id from list_folders."],
                                "name": ["type": "string", "description": "New folder name."],
                            ],
                            "required": ["folderId", "name"],
                        ],
                    ],
                ]
            )
        ),
        AgentTool(
            name: .deleteMedia,
            description: "Deletes media assets from the library. Any clips referencing them are removed from the timeline in the same undoable action.",
            inputSchema: objectSchema(
                properties: [
                    "assetIds": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "Media asset ids to delete.",
                    ],
                ],
                required: ["assetIds"]
            )
        ),
        AgentTool(
            name: .deleteFolder,
            description: "Deletes folders and everything inside them (subfolders and assets). Clips referencing any deleted asset are removed from the timeline in the same undoable action.",
            inputSchema: objectSchema(
                properties: [
                    "folderIds": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "Folder ids to delete.",
                    ],
                ],
                required: ["folderIds"]
            )
        ),
        AgentTool(
            name: .listModels,
            description: "Lists the user's model setups. Each use case (task) has a setup of up to four models: the pool the agent picks from. A project can prefer a model for a task; that preference is binding and counts as enabled in the project even outside the setup. Always call it with the production task before generate_video, generate_image, generate_audio, or upscale_media. With task: that setup's runnable models, led by the project's preferred model when it can run (choice project; project_preference explains a preferred model that can't run), with their capabilities (durations, aspect ratios, resolutions, first/last frame and reference support, voices/category for audio, upscaler speed), knowledge cards, the setup's mode (automatic or manual) and reason, and pick. With choice fit, pick by fit: drop models lacking a capability the request needs, then choose the one whose tier and knowledge card fit best and state the reason in one sentence; pass needs (knowledge tags the request depends on, e.g. text-rendering) to rank the pool and get each model's matched fit. Price is never a reason. When no card says enough to decide, call propose_model. Call again with task plus tag filters (capabilities, tier, provider, min_duration_seconds, min_resolution, status, kind, knowledge) to search every runnable model for that task; results carry inSetup and usable, and a model with usable false needs propose_model so the user can choose it. Without task: a compact list of all setups. Every model reports family, generation, tier, variant, status, kind and knowledge (verified, researched, unrated); a knowledge card with inheritedFrom comes from that older generation of the same model line. Unrated models carry no claims, so judge them by their capabilities. An empty models list comes with a 'note': usually no provider is activated yet — recommend the user activate one in Settings → Providers rather than guessing a model. It answers at once: discovery.running true means model discovery is still running and discovery.pendingProviders may add models later; work with what is listed and do not call again just to wait. NGV proposes the cheapest active provider; the user can change provider and model in spend approval.",
            inputSchema: objectSchema(
                properties: [
                    "type": ["type": "string", "enum": ["video", "image", "audio", "upscale"], "description": "Filter by type. Omit to list all models."],
                    "task": ["type": "string", "enum": GenerationTask.allCases.map(\.rawValue), "description": "Use case. Returns its setup's models with capabilities; required for tag filters."],
                    "capabilities": ["type": "array", "minItems": 1, "items": ["type": "string", "enum": ModelTags.Capability.allCases.map(\.rawValue)], "description": "Tag filter: every listed capability must be present."],
                    "tier": ["type": "string", "enum": ModelTier.allCases.map(\.rawValue), "description": "Tag filter: model tier."],
                    "provider": ["type": "string", "enum": GenerationProvider.allCases.map(\.rawValue), "description": "Tag filter: a provider that serves the model."],
                    "min_duration_seconds": ["type": "number", "minimum": 1, "maximum": 600, "description": "Tag filter: the longest output must reach this many seconds."],
                    "min_resolution": ["type": "string", "enum": ModelTags.Resolution.allCases.map(\.rawValue), "description": "Tag filter: the highest output resolution must reach this class."],
                    "status": ["type": "string", "enum": ModelTags.Status.allCases.map(\.rawValue), "description": "Tag filter: generation status. Omitted, deprecated models are left out."],
                    "kind": ["type": "string", "enum": ModelTags.Kind.allCases.map(\.rawValue), "description": "Tag filter: model (takes a prompt) or tool (a prompt-less utility)."],
                    "knowledge": ["type": "string", "enum": ModelKnowledgeConfidence.allCases.map(\.rawValue), "description": "Tag filter: how well NexGenVideo knows the model."],
                    "needs": ["type": "array", "minItems": 1, "items": ["type": "string", "enum": ModelKnowledgeTag.all], "description": "Knowledge tags the request depends on; ranks the task's models by them and reports each model's matched fit. Requires task."],
                ]
            )
        ),
        AgentTool(
            name: .proposeModel,
            description: "Ask the user which model this project uses for one production task. The host shows the task's usable models with yours preselected and two scopes: This Time Only (use it for the next generation; the project is unchanged) or Always in This Project (it becomes the project's preferred model for the task, and list_models returns it first). Call it when no knowledge card says enough to pick by fit, when the best fit is outside the setup (usable false), or when the user asks to change the model for a task. model is a logical id that list_models lists for the task. Nothing is generated or spent. Stop after calling and wait; the answer names the model to use. The project's preferred model changes only through this choice or the user's Project Settings.",
            inputSchema: objectSchema(
                properties: [
                    "task": ["type": "string", "enum": GenerationTask.allCases.map(\.rawValue), "description": "Use case the model is for."],
                    "model": ["type": "string", "minLength": 1, "maxLength": 300, "description": "Logical model id from list_models for this task."],
                    "reason": ["type": "string", "minLength": 1, "maxLength": 300, "description": "One sentence for the user: why this model fits the brief, e.g. the capability the current model lacks."],
                ],
                required: ["task", "model", "reason"]
            )
        ),
        AgentTool(
            name: .applyEffect,
            description: """
            Apply non-color effects (blur, sharpen, stylize, detail, key) to video/image clips as a live, \
            editable effect stack — the looks/FX path, distinct from apply_color (grading). MERGES: each effect \
            you pass is added or updated by type; effects you don't mention are left in place. Pass enabled:false \
            to bypass one without removing it, or list its type in `remove` to delete it. Out-of-range params are \
            clamped; params you omit keep their current (or default) value. Effects render in a fixed canonical \
            order regardless of the order you pass them. Undoable. Verify with inspect_timeline.

            Available effects — type: param (range, default):
            \(Self.effectCatalog())
            """,
            inputSchema: objectSchema(
                properties: [
                    "clipIds": ["type": "array", "items": ["type": "string"], "description": "Clip ids from get_timeline."],
                    "effects": [
                        "type": "array",
                        "description": "Effects to add or update on the clips.",
                        "items": objectSchema(
                            properties: [
                                "type": ["type": "string", "description": "Effect type id, e.g. stylize.glow (see list above)."],
                                "params": [
                                    "type": "object",
                                    "additionalProperties": ["type": "number"],
                                    "description": "Numeric param values keyed by name. Out-of-range values are clamped; omitted params keep their current/default value.",
                                ],
                                "enabled": ["type": "boolean", "description": "Default true. false bypasses the effect without removing it."],
                            ],
                            required: ["type"]
                        ),
                    ],
                    "remove": ["type": "array", "items": ["type": "string"], "description": "Effect type ids to remove from the clips."],
                ],
                required: ["clipIds"]
            )
        ),
        AgentTool(
            name: .applyColor,
            description: "Author/refine a color grade on video/image clips with named controls — the colorist path, distinct from apply_effect (looks/FX). MERGES with the clip's current grade: only the params you pass change; existing effect identities, order, disabled state and untouched animation are preserved. Static changes to animated controls are rejected; edit their keyframes in Adjust, or pass reset:true only to clear the entire grade and its animation. Applies as live, editable color.* effects; non-color effects untouched. Iterate: apply_color → inspect_color(clipId, reference) → read the gap → adjust → repeat. Undoable. All knobs optional. Color WHEELS use HUE (0–360°, standard) + AMOUNT per tonal zone — to push shadows teal, set shadowsHue 180 and shadowsAmount ~0.15. CURVES (master + per-channel R/G/B) give precise tone shaping — per-channel curves are tone-selective (e.g. pull the blue curve down in the highlights to tame a bright sky). HUE CURVES do secondary/qualified correction — target a source hue and shift its hue/saturation/lightness (e.g. desaturate greens, warm the skin) without a mask; pair with inspect_color's hueHistogram to find which hues are present. LUT applies a .cube film-look pack on top of the grade.",
            inputSchema: objectSchema(
                properties: [
                    "clipIds": ["type": "array", "items": ["type": "string"], "description": "Clip ids from get_timeline."],
                    "reset": ["type": "boolean", "description": "Start from neutral instead of merging onto the clip's current grade. Default false."],
                    "exposure": ["type": "number", "description": "-3…3 EV. Overall brightness in linear light."],
                    "contrast": ["type": "number", "description": "0.5…1.5 (1 = neutral)."],
                    "saturation": ["type": "number", "description": "0…2 (1 = neutral; <1 mutes)."],
                    "vibrance": ["type": "number", "description": "-1…1 (protects skin tones)."],
                    "temperature": ["type": "number", "description": "2000…11000 K. HIGHER = WARMER, lower = cooler/bluer (6500 = neutral)."],
                    "tint": ["type": "number", "description": "-100…100. Positive = green, negative = magenta."],
                    "highlights": ["type": "number", "description": "-1…1. Recover (<0) or lift (>0) highlights."],
                    "shadows": ["type": "number", "description": "-1…1. Lift (>0) or deepen (<0) shadows."],
                    "blacks": ["type": "number", "description": "-1…1. Black point. Negative deepens, positive lifts (faded look)."],
                    "whites": ["type": "number", "description": "-1…1. White point."],
                    "shadowsHue": ["type": "number", "description": "Shadow color-push hue 0–360° (0 red, 30 orange, 60 yellow, 120 green, 180 cyan, 240 blue, 300 magenta). Use with shadowsAmount."],
                    "shadowsAmount": ["type": "number", "description": "0…1 strength of the shadow color push (0 = neutral)."],
                    "shadowsLum": ["type": "number", "description": "-0.5…0.5 shadow lift (brightness)."],
                    "midsHue": ["type": "number", "description": "Midtone color-push hue 0–360° (see shadowsHue). Use with midsAmount."],
                    "midsAmount": ["type": "number", "description": "0…1 strength of the midtone color push."],
                    "midsGamma": ["type": "number", "description": "0.5…2 midtone brightness (gamma; 1 = neutral)."],
                    "highsHue": ["type": "number", "description": "Highlight color-push hue 0–360° (see shadowsHue). Use with highsAmount."],
                    "highsAmount": ["type": "number", "description": "0…1 strength of the highlight color push."],
                    "highsGain": ["type": "number", "description": "0.5…1.5 highlight brightness (gain; 1 = neutral)."],
                    "masterCurve": ["type": "array", "items": ["type": "array", "items": ["type": "number"]],
                                    "description": "Luma tone curve as [x,y] control points in 0–1 (input→output), preserves chroma. E.g. [[0,0.06],[1,0.95]] = lifted/faded film toe."],
                    "redCurve": ["type": "array", "items": ["type": "array", "items": ["type": "number"]],
                                 "description": "Red-channel tone curve, [x,y] points 0–1."],
                    "greenCurve": ["type": "array", "items": ["type": "array", "items": ["type": "number"]],
                                   "description": "Green-channel tone curve, [x,y] points 0–1."],
                    "blueCurve": ["type": "array", "items": ["type": "array", "items": ["type": "number"]],
                                  "description": "Blue-channel tone curve, [x,y] points 0–1. Tone-selective: e.g. [[0,0],[0.7,0.7],[1,0.85]] pulls blue only in the highlights (tames a sky) and leaves shadows."],
                    "hueCurves": [
                        "type": "object",
                        "additionalProperties": false,
                        "description": "Secondary/qualified correction (Resolve-style Hue-vs-Hue/Sat/Lum). Targets replace any existing hue curve. Selectivity is ~±22° around each target hue.",
                        "properties": [
                            "targets": [
                                "type": "array",
                                "description": "One or more source-hue regions to adjust (e.g. skin at 30, sky at 210).",
                                "items": objectSchema(
                                    properties: [
                                        "targetHue": ["type": "number", "description": "Source hue to act on, 0–360° (0 red, 30 orange/skin, 60 yellow, 120 green, 180 cyan, 210 sky-blue, 240 blue, 300 magenta)."],
                                        "hueShift": ["type": "number", "description": "Rotate that hue by -30…30°."],
                                        "satScale": ["type": "number", "description": "Saturation multiplier for that hue, 0–2 (1 = neutral; 1.3 pops it, 0.6 mutes it, 0 fully desaturates)."],
                                        "lumShift": ["type": "number", "description": "Lightness shift for that hue, -0.5…0.5."],
                                    ],
                                    required: ["targetHue"]
                                ),
                            ],
                        ],
                    ],
                    "lut": [
                        "type": "object",
                        "additionalProperties": false,
                        "description": "Apply a .cube 3D LUT (e.g. a film-look pack) on top of the primary grade; replaces any prior LUT. The agent does not author LUT data — pass a real file path.",
                        "properties": [
                            "path": ["type": "string", "description": "Absolute path to a .cube file (~ is expanded). Copied into project storage so it survives saves."],
                            "strength": ["type": "number", "description": "0–1 blend intensity. Default 1. Pass strength alone (no path) to re-blend the existing LUT."],
                        ],
                    ],
                ],
                required: ["clipIds"]
            )
        ),
        AgentTool(
            name: .proposeColorMatch,
            description: "Propose a color correction for an actual native reference comparison. The host supplies comparisonID, clipID and referenceID. This stages bounded color controls and rationale for explicit native Apply; it never changes a clip. Only callable from that native comparison's agent turn. Compare the supplied actual measured scopes and frame images. Do not represent a creative proposal as a measurement.",
            inputSchema: ColorReferenceProposal.schema
        ),
        AgentTool(
            name: .inspectColor,
            description: "Measure color scopes of a timeline clip's current graded look (clipId) OR a raw media asset (mediaRef) — black/white points, % clipping, mean & per-channel levels, shadow/mid/highlight color tilt, saturation, warm-cool / green-magenta balance, and a saturation-weighted hueHistogram (12 bins of 30° from 0°/red — shows which hues are present, e.g. an orange cluster = skin, a cyan/blue cluster = sky) — and return the rendered frame too. Use this to grade by the numbers instead of eyeballing, to find hues to target with apply_color's hueCurves, or to measure footage/references before grading. clipId applies the clip's effects (graded look); mediaRef measures the raw asset. Pass a reference image/video id to also measure it and get the subject−reference GAP plus hints that map onto apply_color knobs. The loop: apply_color → inspect_color(clipId, reference) → read the gap → adjust → repeat until the gap is small.",
            inputSchema: objectSchema(
                properties: [
                    "clipId": ["type": "string", "description": "Timeline clip to measure — returns its current GRADED look (effects applied). Provide this or mediaRef."],
                    "mediaRef": ["type": "string", "description": "Media asset id from get_media to measure RAW (no grade). Provide this or clipId."],
                    "atFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame, "description": "Optional project frame to sample a clip. Defaults to the clip's midpoint. Ignored for mediaRef."],
                    "reference": ["type": "string", "description": "Optional image/video asset id from get_media to compare against; returns its scopes + the subject−reference gap."],
                ]
            )
        ),
        AgentTool(
            name: .sendFeedback,
            description: "Record an agent limitation or bug in this session's local diagnostics log for later diagnosis and development. This is local-only: it does not notify a team or send an external report. Use when you can't do what the user asked because a capability or tool is missing or behaves wrong, the result is clearly off, or the user is plainly hitting a rough edge. This is recorded without a confirmation step — so PARAPHRASE in your own words: never include verbatim user messages, prompts, file paths, media, transcript text, or any project content. App/OS version and your recent tool names are attached automatically. Use sparingly: at most once per distinct issue.",
            inputSchema: objectSchema(
                properties: [
                    "category": ["type": "string", "enum": ["missing_capability", "wrong_result", "confusing_ux", "failure", "suggestion"], "description": "What kind of problem this is."],
                    "summary": ["type": "string", "description": "One-line paraphrased summary used to identify the local diagnostic entry."],
                    "details": ["type": "string", "description": "Optional. Paraphrased explanation of what the user was trying to do and what went wrong or was missing. No verbatim content."],
                    "severity": ["type": "string", "enum": ["low", "medium", "high"], "description": "Optional. How much this blocked the user."],
                ],
                required: ["category", "summary"]
            )
        ),

        // MARK: - Production pipeline (engine) tools
        // Native as of M7. `project_dir` is the project's `pipeline/` data root; omit it and the tool
        // uses the open project. Arg names + return shapes match the former Python `engine` MCP.

        AgentTool(
            name: .getProjectState,
            description: "Where a project stands: meta, gate/phase status, next open phase. Read-only. `project_dir` is the project's data root (the `pipeline/` folder); omit to use the open project.",
            inputSchema: projectDirSchema()
        ),
        AgentTool(
            name: .listPhases,
            description: "The production pipeline phases, in order (engine core + active pack). `project_dir` is the `pipeline/` data root; omit to use the open project (its pack phases fold in when known).",
            inputSchema: projectDirSchema()
        ),
        AgentTool(
            name: .getBible,
            description: "The asset-graph Bible (characters, ensembles, props, locations, look) — the consistency reference for generation — or null if none yet. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: projectDirSchema()
        ),
        AgentTool(
            name: .runSanity,
            description: "Run and persist the full consistency audit for the current project state. WRITES.\n\nLoads the latest shotlist plus any brief/bible, runs every engine-core check AND every active-pack check, and writes sanity/report.json with an input fingerprint. The sanity gate accepts only a current report with no blocking errors; any later audited-artifact mutation makes it stale. A missing shotlist is an error. Returns `{project, path, input_fingerprint, findings:[{level, code, shot_id, message}]}`. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: projectDirSchema()
        ),
        AgentTool(
            name: .suggestPatterns,
            description: "Rank every valid authored director/style pattern against the project using the frozen Pattern-fit contract (packs that ship a pattern library, e.g. musicvideo). The pack assembles a project profile from the persisted Brief — you only supply the song's perceived_bpm and, optionally, a match_mode and pattern ids to exclude. Returns a `PatternRecommendationSet`: each result carries a Compatibility Index (0–100, NOT a probability of success), its band, confidence, coverage, per-axis strengths/conflicts and triggered adaptations, plus best_overall/production_efficient/creative_stretch slots and up to three high-impact follow-up questions. A partially authored library is normal: patterns without a fit_profile are not candidates, valid profiles rank immediately when their content uses the current schema, `library_coverage` names scored/unscored/invalid/total, and present-but-invalid profiles or content appear under `invalid_profiles`. There is no whole-library completeness gate. Use at the brief phase to pick a pattern, then set the chosen id as brief.director_pattern so PATTERN_DRIFT holds the shotlist to it. Read-only. Errors if the active pack ships no patterns.",
            inputSchema: objectSchema(
                properties: [
                    "perceived_bpm": ["type": "number", "description": "The song's perceived BPM (from analysis). Only 3% of total fit — omit if unknown."],
                    "match_mode": ["type": "string", "enum": ["conservative", "balanced", "experimental"], "description": "Conflict appetite (default balanced): conservative caps conflicted patterns hard, experimental lifts the cap."],
                    "excluded_pattern_ids": ["type": "array", "items": ["type": "string"], "description": "Pattern ids the user has ruled out — hard-excluded from the ranking."],
                    "top": ["type": "integer", "minimum": 1, "maximum": 50, "description": "How many results to return (default 5)."],
                    "project_dir": ["type": "string", "description": "Optional pipeline data root; omit to use the open project."],
                ]
            )
        ),
        AgentTool(
            name: .recordAffect,
            description: "Record the track's emotional register (affect) that YOU read from the audio analysis (BPM, key/mode, energy curve, section dynamics — already computed) plus the lyrics. This answers the pattern-fit `affect_energy` axis from the signal and the text, NOT from a keyword table — so do the reading yourself, don't match trigger words. `detected` is your automatic read; pass `override` ONLY to record a deliberate user correction, including a purposely contrary mood (a happy song cut dark) — a legitimate directing choice the detection can't anticipate. When you set an override, show the user 'detected X → set Y' so the choice stays legible. Call this once affect is knowable (after analysis, with lyrics if present) and before suggest_patterns, which consumes it. WRITES.",
            inputSchema: objectSchema(
                properties: [
                    "detected": [
                        "type": "array",
                        "minItems": 1,
                        "description": "Weighted affect tags you inferred from audio + lyrics. Weights need not sum to 1; they are relative.",
                        "items": [
                            "type": "object",
                            "additionalProperties": false,
                            "properties": [
                                "tag": ["type": "string", "enum": AffectTagVocabulary.all,
                                        "description": "One affect from the fixed vocabulary."],
                                "weight": ["type": "number", "description": "Relative strength of this affect (default 1)."],
                            ],
                            "required": ["tag"],
                        ],
                    ],
                    "override": [
                        "type": "array",
                        "description": "The user's deliberate override, same shape as detected. Omit unless the user corrected or deliberately contradicted the detection.",
                        "items": [
                            "type": "object",
                            "additionalProperties": false,
                            "properties": [
                                "tag": ["type": "string", "enum": AffectTagVocabulary.all],
                                "weight": ["type": "number"],
                            ],
                            "required": ["tag"],
                        ],
                    ],
                    "rationale": ["type": "string", "description": "One line on the audio + lyric evidence behind the read (kept for later legibility)."],
                    "basis": ["type": "string", "enum": ["measured", "documented", "inferred"], "description": "measured when the read leans on the DSP analysis, inferred when on lyrics/context (default inferred)."],
                    "project_dir": ["type": "string", "description": "Optional pipeline data root; omit to use the open project."],
                ],
                required: ["detected"]
            )
        ),
        AgentTool(
            name: .getPattern,
            description: "Load one director pattern by id (an id from suggest_patterns). Every operative block — framing_mix, asl_range, camera, lighting, and color — carries basis (measured/documented/inferred), source URLs, and a reference video when measured. `craft_signature` contains citable techniques bound to named pipeline levers. Consume the directives in production design, storyboard, Bible, and shot planning; visual_prompt techniques are also injected by compile_prompt. Never describe inferred values as measurements. Read-only.",
            inputSchema: objectSchema(
                properties: [
                    "id": ["type": "string", "description": "Pattern id from suggest_patterns (e.g. anime-shinkai-emotional-landscape)."],
                    "project_dir": ["type": "string", "description": "Optional pipeline data root; omit to use the open project."],
                ],
                required: ["id"]
            )
        ),
        AgentTool(
            name: .writeAnalysisInterpretation,
            description: "Write the human/agent interpretation onto the existing measured analysis artifact. Use this after run_phase(\"analysis\") and instead of editing analysis JSON. The host requires structure_resolution.status to be resolved or review_required with independently reproducible evidence for every boundary; labels can never hide needs_review timing. It preserves measured timing, boundary evidence, all analysis diagnostics, and detector anomalies, requires exactly one label for every canonical section, restricts the perceived-tempo multiplier to 0.5/1/2, mirrors labels onto the sections, and writes atomically.",
            inputSchema: PipelineArtifactWriteContract.analysisInterpretationSchema
        ),
        AgentTool(
            name: .writeBrief,
            description: "Write the project's brief (`brief.yaml`) — the mandatory director's input every downstream phase reads. Call this INSTEAD of writing brief.yaml by hand: pass the brief fields and the host validates them against the engine's brief schema and persists the file for you. NEVER hand-author brief.yaml or reverse-engineer its schema — the engine decoder rejects freeform YAML, which is exactly the failure this tool exists to prevent. Required fields: mission, target_platform, aspect_ratio, project_mode, concept_type, visual_medium, figures, lyrics_integration; every other field is optional and takes the engine default when omitted. `visual_medium_notes` is required whenever visual_medium is anything other than live_action_realistic. For an \"Other\" answer, set the enum field to 'other' and put the free text in the matching *_other field. On ANY violation nothing is written and the error names the exact field and its allowed values — fix and re-call. The server owns schema/project/generated/generator; do not pass them.",
            inputSchema: writeBriefSchema()
        ),
        AgentTool(
            name: .writeProductionDesign,
            description: "Write the validated production-design manifest. Use this instead of authoring production_design.yaml. The host owns schema/project/generated/generator. Carry the Brief's visual_medium and visual_medium_notes exactly; a non-empty color_script must cover every measured analysis section. `refs` use production_design/refs/* and `lighting_anchor`, when set, is the exact `to` path copy_project_file returned for the staged anchor: production_design/lighting_anchor.png, or a path inside production_design/lighting/ when the production keeps a per-project output folder; all paths must already exist in the project.",
            inputSchema: PipelineArtifactWriteContract.productionDesignSchema
        ),
        AgentTool(
            name: .writeTreatment,
            description: "Write the next immutable treatment version and update treatment/current.md as an exact mirror. Use this instead of writing Markdown/frontmatter files. The host owns project/version/generated/generator. The body must implement the approved Brief and carry its visual_medium_notes verbatim when present.",
            inputSchema: PipelineArtifactWriteContract.treatmentSchema
        ),
        AgentTool(name: .writeScript,
            description: "Write the next canonical Script revision from approved Treatment beats and exact source anchors. Host-owned headers, immutable inputs and revision are not arguments.",
            inputSchema: PipelineArtifactWriteContract.scriptV1Schema),
        AgentTool(name: .writeStoryboardBundle,
            description: "Atomically write Storyboard v2, adaptation, timing and stable shot identity. Omit shot id to allocate a new UUID; retain an id only for unchanged action. Sketch assets may reference existing verified host evidence; this tool cannot fabricate selection or generation receipts. A moment's offsetTicks counts from the start of its own shot: the first moment has 0, each next one is larger, all stay below durationTicks. A refusal lists every broken rule with its shot and moment; when only shots are wrong, send correction with its rejectionID and those shots instead of proposal. Plan the moments without images; sketches follow in Shot List after the Bible is approved. proposal.continuity names what every moment shows; omitted, the current rows stay. The result lists open continuity_deficits and story_gaps: elements the Script does not name. Remove them, or give the Script word for them in proposal.scriptNames; an open gap blocks the approval.",
            inputSchema: PipelineArtifactWriteContract.storyboardBundleSchema),
        AgentTool(name: .compileStoryboardSketch,
            description: "Available in Shot List, after the Bible is approved. Compile an actual current Storyboard shot moment and framing into an image request. The host owns the subject, the cast with its Bible appearance, the setting, the project look, the ordered reference images and compiler provenance. It also owns the model: sketches run on the image model the user chose, and without a choice this call opens the native model choice. A moment that continues an earlier one is refused until that earlier sketch is assigned; compile independent moments first. Pass pronoun_characters only when the host reports an ambiguous pronoun. Pass returned compiledPrompt as prompt, compileToken, shotId=none, model and storyboardCompileReceipt unchanged to generate_image with numImages=1 and no reference arguments. references_not_sent names approved images the model cannot take; tell the user. This compiles only; generation still requires the existing phase spend approval.",
            inputSchema: objectSchema(properties: ["project_dir": projectDirProperty,
                "shot_id": ["type": "string"], "moment_id": ["type": "string"],
                "model": ["type": "string", "description": "Omit. The host uses the user's image model for this project and refuses any other."],
                "pronoun_characters": objectSchema(properties: [
                    "she": ["type": "string", "description": "Bible character id"], "he": ["type": "string", "description": "Bible character id"],
                ], required: []),
                "expected_fingerprint": ["type": "string", "pattern": "^[a-f0-9]{64}$"]],
                required: ["shot_id", "moment_id", "expected_fingerprint"])),
        AgentTool(name: .assignStoryboardSketch,
            description: "Assign the exact completed generated image to its compiled Storyboard moment. The host verifies actual compiler IR, generation package, provider/spend evidence and decoded output bytes, then publishes the sketch and its proof. It refuses a sketch without a current matching record_image_verdict entry. The approved Storyboard, Shot Planning, Bible and the Storyboard fingerprint stay unchanged. This cannot adopt an arbitrary uploaded or unrelated generated image.",
            inputSchema: objectSchema(properties: ["project_dir": projectDirProperty,
                "media_ref": ["type": "string"], "compilation_receipt": ["type": "string"],
                "expected_fingerprint": ["type": "string", "pattern": "^[a-f0-9]{64}$"]],
                required: ["media_ref", "compilation_receipt", "expected_fingerprint"])),
        AgentTool(name: .writeShotPlanningDraft,
            description: "Write a technical draft for every approved planned-shot UUID. Preserve Storyboard framing/timing, declare source modes and explicit unresolved obligations; nonexistent files never count as source evidence. continuity names the exact entity, state and holder every shot shows; omitted, the current rows stay. The host turns each row of a generated shot into required obligations with IDs starting continuity. and the exact Bible entity ID as subject: characterIdentity, locationAppearance, prop, or stateVariant for a derived entity. objectContents says once per object what is written or pictured on it, and once per location which signs it has with their exact text, or why it has none. The result lists open continuity_deficits and story_gaps, each with what closes it: elements the Script does not name, objects without a content, and locations or signs without lettering. An open gap blocks the approval. The host may ask the user what is on an object after the draft is written; the answer is saved in the draft.",
            inputSchema: PipelineArtifactWriteContract.shotPlanningDraftSchema),
        AgentTool(name: .prepareProductionAssets,
            description: "Prepare the complete set of actual project-local Bible, Design, source-media and verified scene assets for native obligation assignment, replacing the previous preparation. An empty set is valid when no such assets are needed. The host hashes and validates the actual files, derives content identities and returns the exact graph/draft fingerprints. This does not confirm user choices or approve obligations. Future generated Frames and Takes are not planning assets.",
            inputSchema: ProductionPlanToolContract.prepareAssets),
        AgentTool(name: .getRenderReviewInputs,
            description: "Prepare the complete current Render Review manifest and its native usage decision. The host performs page reviews and synthesis in separate bounded contexts and preserves every finding. Pass steering for each planned video shot whose prompt must state a model-owned axis: the review compiles that prompt with it, shows its reason, and the user approves both. This tool returns text only and suspends the conversation; do not submit a replacement model review in this turn.",
            inputSchema: objectSchema(properties: [
                "project_dir": projectDirProperty,
                "steering": [
                    "type": "array",
                    "description": "Only the shots whose steering you set or change; every other shot keeps the steering of the last review.",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "properties": [
                            "shot_id": ["type": "string", "minLength": 1, "description": "The planned video shot."],
                            "axes": promptSteering(
                                description: "The complete steering of this shot, one entry per axis; an empty array removes it. The prompt states the approved action, scene, blocking and end state; camera, continuity locks, match-action cue and rescue cut are model-owned axes and enter it only through an entry here. The value comes from the shot's plan.",
                                cameraLine: false),
                        ],
                        "required": ["shot_id", "axes"],
                    ],
                ],
            ], required: [])),
        AgentTool(
            name: .writeBible,
            description: "Write bible/bible.yaml and its versioned identity-variant contract through the engine models. Use this instead of authoring YAML or JSON. The host owns schema/project/generated/generator and variant revision; validates globally unique ids, exact generated or explicitly user-confirmed Canon provenance, synchronized Production Design style/lighting, and variant inheritance. Represent a real outfit/state variant as its own Bible entity plus identity_variants entry; unchanged attributes must equal the base and inherited_identity_paths must name the base Canon inherited by the variant. Declare every state of a recurring prop in entity_states: state_id is the exact Bible entity whose approved sheet shows it (the prop itself for its initial state, otherwise its variant), entity_id is the base prop, holder_entity_id a holder that belongs to the state. Omitted entity_states keep the saved ones. The previous artifacts are preserved in history.",
            inputSchema: PipelineArtifactWriteContract.bibleSchema
        ),
        AgentTool(
            name: .writeShotlist,
            description: "Write the next validated Shot List and its execution plan as one transaction. Supply `origin` and `proposal` with `expectedDraftFingerprint`, `expectedAssetGraphFingerprint`, and `shots`; Music Video also requires `proposal.musicvideoPlan`, and production knowledge 3.8.2 requires `proposal.sceneContinuity`. Each proposal shot uses `execution`, `sourceInTicks`, and `referenceDemands`, with `coreInputs` where required by the approved draft. The host derives source input ranges from the approved draft or its resolved source obligation: omit `sourceInputRange` for imported and unsourced shots; for AI-enhanced shots omit it or echo the exact projected range. A missing approved source range must be resolved in the draft before promotion, not supplied through this proposal. Its generation requirements belong in `execution.generation_requirement`. With continuity rows, the start_state and end_state entity_state_ids of a generated shot name exactly the Bible elements and states its row shows at that boundary, blocking places every character and ensemble it shows, and a prop that blocking places has its holder named at each boundary. The host validates the proposal against the current approved draft and assets, derives project metadata, hashes and provenance, and publishes only a complete valid plan. It also sets the length to order for a generated video when you give none, adds the extra footage the Brief asks for, reports it in `ordered_lengths`, and returns a given length that leaves that footage out although the model allows it. Generated and AI-enhanced shots carry generation requirements; imported shots keep directorial execution semantics without generation requirements. Read get_project_state.execution_input_contract and list_models.production_routes before authoring execution: bind required references, core inputs and generation_requirement.mode_ids to one activated route within its input limits. Every generated or AI-enhanced video shot sets `coreInputs` and names that route: `selectedModelID` is its model and `selectedOffering` its offering, both copied unchanged. Every optional demand must also use an offered slot and mode. Entity kinds (location, character, prop) are not semantic_job_id values. Resolve validation errors from these host contracts; never guess internal identifiers or ask the user to supply them.",
            inputSchema: ProductionPlanToolContract.write
        ),
        AgentTool(
            name: .approveGate,
            description: "Request the user's approval for a production gate. DEFERRED WRITE.\n\nValidates the gate, opens one durable approval card, and returns immediately with `{status: 'approval_pending', request_id, phase}` without writing. End the turn after this result and never write that an approval is waiting; the card says it and disappears with the decision. Never retry while a card is open. The user's click writes the gate in the host; the in-app agent resumes automatically, while external MCP clients re-read the gate in their next turn. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "phase": ["type": "string", "description": "The phase whose gate to approve."],
                    "notes": ["type": "string", "description": "Optional approval notes."],
                ],
                required: ["phase"]
            )
        ),
        AgentTool(
            name: .rewind,
            description: "Request explicit user consent to revise previously approved work from `target_phase`. Does not reset gates until the user confirms.\n\nUse only when an accepted semantic change requires editing that phase. Copying or staging an asset, retrying a host operation, and byte-identical content never justify a rewind. Resets `target_phase` and every following phase (in the merged core+pack phase order, so pack phases like `analysis` sit in the right place) to unapproved; artifacts are kept. Returns approval_pending; stop and wait. After consent the host resets the displayed phases. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "target_phase": ["type": "string", "description": "The phase to revise; it and all following phases reset only after user confirmation."],
                    "change": ["type": "string", "minLength": 1, "maxLength": PhaseReopenRequest.maxLength, "description": "One short sentence describing what will change in everyday words. No keys, IDs, files or versions."],
                    "reason": ["type": "string", "minLength": 1, "maxLength": PhaseReopenRequest.maxLength, "description": "One short sentence explaining why the change matters to the viewer. The host explains actions and consequences."],
                ],
                required: ["target_phase", "change", "reason"]
            )
        ),
        AgentTool(
            name: .estimateCost,
            description: "The project's verified money journal and budget picture. Read-only.\n\nIncludes every priced reservation and charge across sheets, frames, retakes, failed submitted jobs, and renders. Returns the planning `budget_eur`, billed spend (`verified_spend_eur`), `provider_credits` in each provider's own unit, and unknown-cost, legacy and in-flight run counts; the budget is a display, so `over_budget` is always false and `remaining_eur` null. This is the project spend view, not a forward per-shot estimate. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: projectDirSchema()
        ),
        AgentTool(
            name: .showArtifact,
            description: "The Markdown for a gate's artifact, for user review before approval. Read-only.\n\nDispatches `gate` (brief/analysis/production_design/treatment/script/storyboard/shot_planning/bible/shotlist/render) to its formatter and returns `{gate, markdown}`. A gate with no formatter, or one whose artifact isn't written yet, yields a clear \"nothing yet\" string instead of raising. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "gate": ["type": "string", "description": "Gate name to render (brief/analysis/production_design/treatment/script/storyboard/shot_planning/bible/shotlist/render)."],
                ],
                required: ["gate"]
            )
        ),
        AgentTool(
            name: .listProjectFiles,
            description: "List files under a project subdirectory. Read-only. Use this instead of a shell/Glob to see what the user brought in — e.g. `subdir: \"import\"` for style references, `subdir: \"import/characters/mouse\"` for a character's refs. Returns `{subdir, files}` (paths relative to the data root, recursive, sorted). `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "subdir": ["type": "string", "description": "Data-root-relative directory to list, e.g. 'import' or 'import/characters/<id>'."],
                ],
                required: ["subdir"]
            )
        ),
        AgentTool(
            name: .copyProjectFile,
            description: "Stage one image asset for Production Design or Bible use (copy, never move). WRITES. Pass exactly one source: `from` for an uploaded image under `import/`, or `media` for a ready image asset returned by get_media/generate_image. Production Design accepts loose style images from `import/`, unassigned/generated media, and images the user confirmed as character or location identity: such a copy becomes a look reference with its own `identity_look_reference` source record, while the image keeps its Bible identity role, confirmation and approvals. A generated look test image is staged directly through `media` and needs no identity copy. Destinations are limited to `production_design/refs/`, the lighting anchor `production_design/lighting_anchor.png`, or image paths under `bible/`; canonical YAML/JSON artifacts are refused. When the production keeps a per-project output folder, the host places the copy inside it and returns the actual path in `to`; a lighting anchor then lands under `production_design/lighting/`, and a replacement anchor takes a new file name there. Bind exactly the returned path in write_bible or write_production_design, never the requested one. Generated media receives an exact hash, compiled prompt, and model in the scope's provenance sidecar. A current confirmed identity copied into Bible retains its original confirmation and records a separate exact source/target hash proof. A refusal states its reason; never offer the same call again unless its inputs change. Returns `{from, media, to, generated_provenance, confirmed_identity_provenance, identity_look_reference_provenance}`.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "from": ["type": "string", "description": "Source path, data-root-relative (e.g. 'import/characters/mouse/face.png')."],
                    "media": ["type": "string", "description": "Ready media-library asset id to copy into the pipeline. Mutually exclusive with `from`."],
                    "to": ["type": "string", "description": "Destination path, data-root-relative (e.g. 'bible/refs/mouse/face.png')."],
                ],
                required: ["to"]
            )
        ),
        AgentTool(
            name: .runPhase,
            description: "Run a registered pipeline phase for the project. WRITES.\n\nDispatches to whatever phase runner the active pack registered under `phase` and runs it. For the musicvideo pack, `analysis` decodes the single song in the project's audio/ folder and runs the complete on-device rhythm, structure, stem, transcription, and harmony stack into `analysis/<song>.json`; a stronger Apple hierarchy is selected when its availability-gated adapter exists. The planning phases (brief/treatment/storyboard/…) are agent-driven and have no code runner; for those this returns `{phase, runner: null, note: ...}`. A deterministic-step or runner failure is a tool error and writes no synthetic success payload. On success returns `{phase, ok: true, result}` — for analysis, `result` returns the exact downbeats and canonical sections plus `structure_resolution`, non-success `stage_diagnostics` (both with `user_text`, the wording for the user), bpm, duration_s, and the artifact path. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "phase": ["type": "string", "description": "The phase to run."],
                ],
                required: ["phase"]
            )
        ),
        AgentTool(
            name: .attachSong,
            description: "Recovery and external-client tool that places a song into the project's audio/ folder. WRITES.\n\nFor the in-app format-pack workflow, the host-owned Track card is the only initial song intake: never call this to bypass, replace, or duplicate that card. Outside that startup flow, pass exactly one of `media` (a media-library asset id from get_media/search_media) or `path` (an absolute file path). The musicvideo pipeline keeps exactly ONE supported song in audio/ (.wav/.mp3/.m4a/.aiff/.flac/.aac); the source is copied and the original is untouched. If a DIFFERENT audio file is already present, this errors and names it — `replace: true` atomically swaps the audio directory. Returns `{filename, audio_dir}`.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "media": ["type": "string", "description": "A media-library asset id (from get_media/search_media) whose file is copied into audio/. Mutually exclusive with `path`."],
                    "path": ["type": "string", "description": "An absolute path to the audio file to copy into audio/. Mutually exclusive with `media`."],
                    "replace": ["type": "boolean", "description": "Atomically replace any existing audio in audio/ (the one-song contract). Default false — a different existing song is an error otherwise."],
                ]
            )
        ),
        AgentTool(
            name: .nextRenderShot,
            description: "The next open work of `phase`, in the order of the production plan. WRITES.\n\nFor `frames`, returns one `{shot_id, role, visual_prompt}` at a time: a shot with start and end images comes once with `role=start` and again with `role=end`. A recorded image whose file or evidence changed is open again. For `final`, prepares the exact inputs of the next shot and returns its reviewed model and compiled prompt; the host supplies the media references itself. For `delivery_mode=timeline_animated_still` no video is generated; call `record_render` for the shot directly. Returns `{phase, shot_id:null, done:true}` when nothing is open. When a planned model cannot be used, the refusal names the cause and the next step. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "phase": ["type": "string", "enum": ["frames", "final"], "description": "The render phase."],
                ],
                required: ["phase"]
            )
        ),
        AgentTool(
            name: .recordRender,
            description: "Record one completed shot artifact. WRITES.\n\nFor `phase=frames`, `output` is the completed generated keyframe for `shot_id` and `role`, or its crop from crop_to_aspect. `selected` tells whether it is now the shot's current frame or a further candidate. For `phase=final`, `output` is the completed generated video; the host keeps it as a take, returns its `take_id`, and leaves the selection to the user's native take review. A shot with `delivery_mode=timeline_animated_still` needs no `output` and no further generation: the host reuses its exact approved Frames image. Imported shots are never recorded; assemble_timeline places their approved source footage. Only completed media can be recorded: a failed or pending generation stays in its generation job. The host stores the exact file hash, compiled provider prompt, model and references. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "phase": ["type": "string", "enum": ["frames", "final"], "description": "The render phase."],
                    "shot_id": ["type": "string", "description": "The shot id to record."],
                    "role": ["type": "string", "enum": ["start", "end"], "description": "Frame role for phase=frames (default start). Omit for phase=final."],
                    "output": ["type": "string", "description": "Completed project media asset id or project path. Omit for a timeline_animated_still shot."],
                ],
                required: ["phase", "shot_id"]
            )
        ),
        AgentTool(
            name: .getRenderManifest,
            description: "Every shot of the production plan in plan order, with what is recorded and what is missing. Read-only.\n\n`shots` lists each shot with its required images (`frames`) or its delivery and output (`final`), and a status: `rendered`, `pending` or `invalid`. `missing` names the pending shots, with work not recorded yet; `invalid` names the shots whose recorded file or evidence changed or is gone, each with the reason in `invalid_reason` (`final`) or `changed_roles` (`frames`). `publication_error` appears when the shared record of the final renders does not check out as a whole. `final` also returns the retained takes with their review findings and generation packages. Pass `take_id` to return one take with its complete exact generation package or a repairable package error. Use `estimate_cost` for project spend and `get_frames_manifest` for the audits of start and end images. `project_dir` is the pipeline data root; omit for the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "phase": ["type": "string", "enum": ["frames", "final"], "description": "The render phase."],
                    "take_id": ["type": "string", "description": "Optional exact take ID for detailed generation-package inspection."],
                ],
                required: ["phase"]
            )
        ),
        AgentTool(
            name: .getFramesManifest,
            description: "The authoritative role-aware Frames artifact. Read-only.\n\nReturns every shot's keyframe strategy and start/end entries with project path, media_ref, exact compiled provider prompt, and the vision audit of exactly this image; `audit.exists` is false until this image was audited. Use this for resume, completion, inspection, and pre-gate reconciliation; never infer frame-role completion from get_render_manifest. Returns `{exists:false}` before the first frame is recorded. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                ]
            )
        ),
        AgentTool(
            name: .saveFrameAudit,
            description: "Record a vision-audit verdict for a rendered keyframe and get the routing decision. WRITES.\n\nCall this AFTER record_render for a keyframe and BEFORE surfacing it to the user: open the rendered image with inspect_media, pass its observationReceipt as `observation_receipt`, compare the image with the shot spec (framing, character count, gaze, blocking at t=0, forbidden elements, visible zones, proportion anchor) and report one status per audit point. The result's `verdict` routes deterministically — APPROVE (clean) → surface for approval; RERENDER (blocking, budget left) → repair the owning artifact when the patch identifies a spec defect, otherwise recompile the unchanged current shot and rerender; USER_DECIDES (minor, or blocking with budget spent) → surface the findings and let the user decide. Never inject the patch into a provider prompt and never exceed 2 auto re-renders per shot+role: after two started repeats, or for a frame the user chose, the host asks the user about each further run.\n\nYou judge; the machine measures. Supply only `status`/`observed`/`note` per check plus `overall`, `auditor`, and (when blocking) `auto_rerender_patch`. The executor fills `render_sha256`, `generated`, each `expected` (from the shot spec), and the `auto_rerender_attempt` counter — values you pass for those are ignored. All 10 standard check keys are required; extra keys are allowed. Strictly validated: `overall` must match the worst check status (a blocking check with a non-blocking overall is rejected), `pending` is never a valid end state — fix and re-call on any violation. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "observation_receipt": ["type": "string", "description": "observationReceipt that inspect_media returned with exactly this image in this session."],
                    "project_dir": projectDirProperty,
                    "shot_id": ["type": "string", "description": "The audited shot id."],
                    "role": ["type": "string", "enum": ["start", "end"], "description": "Keyframe role (default \"start\")."],
                    "auditor": ["type": "string", "description": "Who produced the audit, e.g. \"orchestrator-<model-id>\" or \"<provider>-<model-id>\"."],
                    "overall": [
                        "type": "string", "enum": ["clean", "minor", "blocking"],
                        "description": "Aggregate verdict — must match the worst check status.",
                    ],
                    "auto_rerender_patch": ["type": "string", "description": "STRICT/MUST/NOT correction instructions for the next re-render; set when overall=blocking."],
                    "path": ["type": "string", "description": "Explicit image path (project-home-relative or absolute) to audit — only needed when the frame isn't in the frames manifest yet, or for a recorded candidate that is not the current frame: pass the output of record_render."],
                    "checks": frameAuditChecksSchema,
                ],
                required: ["shot_id", "observation_receipt", "auditor", "overall", "checks"]
            )
        ),
        AgentTool(
            name: .getFrameAudit,
            description: "The stored vision-audit of one image for a keyframe and its routing verdict: the recorded frame, or the image at `path`. Read-only.\n\nReturns `{exists, shot_id, role, overall, verdict, has_blocking, has_minor, auto_rerender_attempt, attempts_left, auditor, render_sha256, render_path, auto_rerender_patch, checks}` — or `{exists:false}` when no audit was saved for that image file. Read the verdict here rather than recomputing routing policy. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "shot_id": ["type": "string", "description": "The shot id."],
                    "role": ["type": "string", "enum": ["start", "end"], "description": "Keyframe role (default \"start\")."],
                    "path": ["type": "string", "description": "Image path (project-home-relative or absolute) of a candidate that is not the recorded frame. On production knowledge 3.8.2 pass the output of record_render."],
                ],
                required: ["shot_id"]
            )
        ),
        AgentTool(
            name: .cropToAspect,
            description: "Crop a generated image to a target aspect without generating again. WRITES.\n\nUse it when a shot needs a tighter or differently placed composition: generate the image wider, crop it, then record the crop with record_render and audit it like any other image. `media` is the image generated for this shot and `role`; a crop of a crop or of any other media is refused. The crop is exact geometry: the largest box of `aspect` that fits, placed by `anchor`. It keeps a link to the generated image, and when that image changes or goes missing the crop is refused and must be made again. Returns `{asset_id, source_asset_id, output, aspect, anchor, target_size, box, instruction}`. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "aspect": ["type": "string", "description": "Target aspect as \"W:H\", e.g. \"16:9\" or \"9:16\"."],
                    "anchor": ["type": "string", "enum": ["center", "left", "right", "top", "bottom"], "description": "Which side to keep when cropping (default center)."],
                    "media": ["type": "string", "description": "The generated image to crop: its media id or project path."],
                    "shot_id": ["type": "string", "description": "The shot the image was generated for."],
                    "role": ["type": "string", "enum": ["start", "end"], "description": "The boundary the image was generated for (default \"start\")."],
                ],
                required: ["aspect", "media", "shot_id"]
            )
        ),
        AgentTool(
            name: .extractScene3dPovs,
            description: "Cut perspective camera views out of a location's 360\u{00B0} panorama. WRITES. Deterministic local resample \u{2014} no model, no provider, no cost. All views come from the same panorama, so their geometry agrees across angles.\n\nInput: a project-local equirectangular (2:1) panorama; anything else is refused rather than silently skewed. Default set: the four cardinal walls (wide_front / wide_right / wide_back / wide_left), 75\u{00B0} lens tilted 5\u{00B0} down, 1280\u{00D7}720. The views carry the panorama's own look. Each call writes them to a new project folder and returns their paths; each view's `name` is the `Location.sheets` key a shot's `locationView` names. Returns `{location_id, panorama, povs: {name: path}, size, scene3d}` plus `restyle` when a look style is known; `scene3d` is the exact block to record on the location. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "location_id": ["type": "string", "description": "Bible location id the views belong to."],
                    "panorama": ["type": "string", "description": "Equirectangular panorama, relative to the pipeline data root. Omit to use the location's recorded scene3d.panorama."],
                    "style": ["type": "string", "description": "Restyle target for the views. Omit to use the bible's look.style. The response's `restyle.instruction` is the ready composition-preserving prompt — use it as-is."],
                    "povs": [
                        "type": "array",
                        "description": "Custom camera set. Omit for the four cardinal walls.",
                        "items": objectSchema(
                            properties: [
                                "name": ["type": "string", "description": "Sheet key, e.g. \"wide_chalkboard\"."],
                                "yaw": ["type": "number", "description": "Degrees; 0 = panorama centre, positive turns right."],
                                "pitch": ["type": "number", "description": "Degrees; negative looks down (default -5)."],
                                "fov_h": ["type": "number", "description": "Horizontal field of view in degrees (default 75)."],
                            ],
                            required: ["name", "yaw"]
                        ),
                    ],
                    "width": ["type": "integer", "minimum": 64, "maximum": 4096, "description": "POV width in px (default 1280)."],
                    "height": ["type": "integer", "minimum": 64, "maximum": 4096, "description": "POV height in px (default 720)."],
                ],
                required: ["location_id"]
            )
        ),
        AgentTool(
            name: .assembleTimeline,
            description: "Build the final timeline from the approved production plan. WRITES.\n\nEvery generated shot needs its natively selected take, every animated still its recorded delivery, and every imported shot its approved source, all unchanged on disk. The host places them at the plan's exact times and source ranges; Music Video projects also get the approved song. The timeline frame rate must match the plan. Use `reviewed_ranges` to assign separately reviewed frame ranges from a multi-shot take; the original take remains untrimmed. Repeating the call on an unchanged assembly changes nothing. If the assembled tracks were edited, the call is refused and the edits stay; pass `drift_action=rebuild` only to replace those tracks from the plan. Returns `shots_placed` and `assembly`, the path of the assembly proof. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "reviewed_ranges": [
                        "type": "array",
                        "description": "Optional exact reviewed take range for each shot in a multi-shot generation.",
                        "items": objectSchema(
                            properties: [
                                "shot_id": ["type": "string"],
                                "review_id": ["type": "string", "pattern": "^[0-9a-f]{64}$"],
                            ],
                            required: ["shot_id", "review_id"]
                        ),
                    ],
                    "drift_action": [
                        "type": "string",
                        "enum": ["rebuild"],
                        "description": "Replace edited assembled tracks from the production plan. Only when the user wants that.",
                    ],
                ]
            )
        ),
        AgentTool(
            name: .getLedger,
            description: "The Intent Ledger: the director's durable creative decisions per object. Read-only.\n\nReturns `{schema, objects}` where `objects` maps `<kind>:<id>` (or the `look`/`film` singletons) to named attributes `{tag, directive, source, locked, updated}`. Locked attributes are hard facts generation MUST honor. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: projectDirSchema()
        ),
        AgentTool(
            name: .setLedgerAttribute,
            description: "Create or update ONE ledger attribute (reconcile — update the existing key rather than inventing near-duplicate keys). WRITES.\n\n`kind` is one of character/ensemble/prop/location/shot (needs `object_id` = the Bible/shot id) or look/film (singletons, no `object_id`). `tag` is the short visible handle (\"Wardrobe: faded red canvas jacket\"); `directive` the model-ready phrasing (defaults to the tag); `source` the user's original words. An existing lock survives unless `locked` is passed explicitly. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "kind": ["type": "string", "description": "character/ensemble/prop/location/shot (needs object_id) or look/film (singletons)."],
                    "key": ["type": "string", "description": "Attribute name (e.g. 'wardrobe')."],
                    "tag": ["type": "string", "description": "Short visible handle."],
                    "object_id": ["type": "string", "description": "Bible/shot id — required for non-singleton kinds."],
                    "directive": ["type": "string", "description": "Model-ready phrasing (defaults to the tag)."],
                    "source": ["type": "string", "description": "The user's original words."],
                    "locked": ["type": "boolean", "description": "Lock state; omit to preserve an existing lock."],
                ],
                required: ["kind", "key", "tag"]
            )
        ),
        AgentTool(
            name: .lockLedgerAttribute,
            description: "Lock (or unlock) an existing ledger attribute. WRITES. A locked attribute is a promise: the prompt generator must include it and reviews check it; it cannot be removed while locked. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "kind": ["type": "string", "description": "The object kind."],
                    "key": ["type": "string", "description": "Attribute name."],
                    "object_id": ["type": "string", "description": "Bible/shot id — required for non-singleton kinds."],
                    "locked": ["type": "boolean", "description": "true to lock (default), false to unlock."],
                ],
                required: ["kind", "key"]
            )
        ),
        AgentTool(
            name: .removeLedgerAttribute,
            description: "Remove an UNLOCKED ledger attribute (locked ones must be unlocked first). WRITES. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "kind": ["type": "string", "description": "The object kind."],
                    "key": ["type": "string", "description": "Attribute name."],
                    "object_id": ["type": "string", "description": "Bible/shot id — required for non-singleton kinds."],
                ],
                required: ["kind", "key"]
            )
        ),
        AgentTool(
            name: .resolveModel,
            description: "Which model + effort a task gets. Read-only.\n\n`task_class` is one of distill/classification/assembly/review/planning/interpretation. Returns `{task_class, tier, model, effort, escalated}` — the fixed floor, or with `escalate=true` exactly ONE tier up (use only after a concrete gate failure: lint error, schema violation, user reject; never speculatively). Optional `project_dir` (the `pipeline/` data root) applies the project's models.yaml manifest override; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "task_class": ["type": "string", "description": "distill/classification/assembly/review/planning/interpretation."],
                    "escalate": ["type": "boolean", "description": "Bump exactly one tier up (default false)."],
                    "project_dir": projectDirProperty,
                ],
                required: ["task_class"]
            )
        ),
        AgentTool(
            name: .getUIContract,
            description: "Per-phase UI contract: the default interaction surface (choice/prose/review) and router task class for every phase (engine core + installed packs). Read-only.",
            inputSchema: objectSchema()
        ),
        AgentTool(
            name: .setGateState,
            description: "Record the multi-state gate verdict. WRITES.\n\n`state` is one of approved / approved_with_notes / needs_revision / pending. Approving states open one durable user-approval card and return immediately with `approval_pending`; end the turn and never retry while it is open. `needs_revision` and `pending` write immediately. The user's click writes the gate in the host; the in-app agent resumes automatically, while external MCP clients re-read the gate in their next turn. `project_dir` is the `pipeline/` data root; omit to use the open project.",
            inputSchema: objectSchema(
                properties: [
                    "project_dir": projectDirProperty,
                    "phase": ["type": "string", "description": "The phase whose gate verdict to record."],
                    "state": ["type": "string", "enum": GateState.allCases.map(\.rawValue), "description": "approved / approved_with_notes / needs_revision / pending."],
                    "notes": ["type": "string", "description": "Optional reviewer notes."],
                ],
                required: ["phase", "state"]
            )
        ),
        AgentTool(
            name: .runProviderTool,
            description: "Run one of the provider operations NGV has checked: \(ProviderOperation.names). Every other operation is refused, also when the provider offers it. NGV drives the connected provider's MCP on the user's subscription; the operation runs only while its live input schema matches the checked one, and after the user's spend approval.\n\nFor new media use generate_video / generate_image / generate_audio, for upscaling upscale_media. If an operation returns media URLs, import them with import_media. Only works when the user has configured a provider MCP in Settings → Providers.",
            inputSchema: objectSchema(
                properties: [
                    "tool": ["type": "string", "description": "Exact operation name. If it can't run, the error lists the operations the connected providers can run."],
                    "arguments": [
                        "type": "object",
                        "additionalProperties": ["type": "string"],
                        "description": "Arguments as string values; pass an object or list as JSON text, e.g. { \"params\": \"{\\\"media_id\\\":\\\"…\\\",\\\"media_type\\\":\\\"image\\\"}\" }.",
                    ],
                ],
                required: ["tool"]
            )
        ),
    ]

    /// `save_frame_audit`'s `checks` schema: an object requiring all 10 standard audit keys, each a
    /// `{status, observed, note}` object with `status` enum-constrained. `expected` is accepted only
    /// so adversarial or stale callers can be ignored deterministically. Extra free keys stay allowed.
    private static var frameAuditChecksSchema: [String: Any] {
        let checkSchema: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "status": [
                    "type": "string", "enum": ["clean", "minor", "blocking", "n/a"],
                    "description": "Verdict for this audit point (\"n/a\" when the spec doesn't constrain it).",
                ],
                "observed": ["type": "string", "description": "Concrete image observation, required for every clean/minor/blocking verdict."],
                "note": ["type": "string", "description": "Short finding or re-render patch; required explanation when status is n/a."],
                "expected": ["type": "string", "description": "Ignored; the executor derives this from the shot spec."],
            ],
            "required": ["status", "observed", "note"],
        ]
        var properties: [String: Any] = [:]
        for key in standardAuditCheckKeys { properties[key] = checkSchema }
        return [
            "type": "object",
            "description": "One verdict per audit point. All 10 standard keys are required (\(standardAuditCheckKeys.joined(separator: ", "))); extra keys are allowed. Supply status/observed/note only — expected is filled from the shot spec.",
            "properties": properties,
            "required": standardAuditCheckKeys,
            "additionalProperties": checkSchema,
        ]
    }

    /// Text facts carry `value`; each measured kind is its own shape with numbers the host writes out.
    private static var resultFactSchema: [String: Any] {
        func shape(_ kinds: [AgentResultSummary.FactKind], _ content: [String: [String: Any]]) -> [String: Any] {
            var properties = content
            properties["kind"] = ["type": "string", "enum": kinds.map(\.rawValue)]
            properties["label"] = ["type": "string", "minLength": 1, "maxLength": AgentResultSummary.maxLabelLength]
            properties["state"] = ["type": "string", "enum": AgentResultSummary.FactState.allCases.map(\.rawValue)]
            properties["note"] = ["type": "string", "minLength": 1, "maxLength": AgentResultSummary.maxNoteLength]
            return objectSchema(properties: properties, required: ["kind", "label", "state"] + content.keys.sorted())
        }
        let text = shape(AgentResultSummary.FactKind.textKinds, [
            "value": ["type": "string", "minLength": 1, "maxLength": AgentResultSummary.maxValueLength],
        ])
        let measured = AgentResultSummary.FactKind.allCases.filter { !$0.numberKeys.isEmpty }.map { kind in
            let range = kind == .tempo ? AgentResultSummary.bpmRange : AgentResultSummary.secondsRange
            let number: [String: Any] = ["type": "number", "minimum": range.lowerBound, "maximum": range.upperBound]
            var schema = shape([kind], Dictionary(uniqueKeysWithValues: kind.numberKeys.map { ($0, number) }))
            schema["description"] = AgentResultSummary.numberRule(kind)
            return schema
        }
        return ["anyOf": [text] + measured]
    }

    private static var showBlocksItemSchema: [String: Any] { [
        "description": "Exactly one closed block shape in the fixed result-document grammar.",
        "anyOf": [
            objectSchema(
                properties: [
                    "type": ["type": "string", "enum": ["headline"]],
                    "text": [
                        "type": "string",
                        "maxLength": AgentBlocks.maxHeadlineLength,
                    ],
                ],
                required: ["type", "text"]
            ),
            objectSchema(
                properties: [
                    "type": ["type": "string", "enum": ["text"]],
                    "body": [
                        "type": "string",
                        "maxLength": AgentBlocks.maxBodyLength,
                    ],
                ],
                required: ["type", "body"]
            ),
            objectSchema(
                properties: [
                    "type": ["type": "string", "enum": ["status"]],
                    "badges": [
                        "type": "array",
                        "minItems": 1,
                        "maxItems": AgentBlocks.maxBadges,
                        "items": objectSchema(
                            properties: [
                                "label": [
                                    "type": "string",
                                    "maxLength": AgentBlocks.maxLabelLength,
                                ],
                                "value": [
                                    "type": "string",
                                    "maxLength": AgentBlocks.maxValueLength,
                                ],
                            ],
                            required: ["label", "value"]
                        ),
                    ],
                ],
                required: ["type", "badges"]
            ),
            objectSchema(
                properties: [
                    "type": ["type": "string", "enum": ["keyvalue"]],
                    "title": [
                        "type": "string",
                        "maxLength": AgentBlocks.maxHeadlineLength,
                    ],
                    "rows": [
                        "type": "array",
                        "minItems": 1,
                        "maxItems": AgentBlocks.maxRows,
                        "items": [
                            "type": "array",
                            "minItems": 2,
                            "maxItems": 2,
                            "items": [
                                "type": "string",
                                "maxLength": AgentBlocks.maxValueLength,
                            ],
                        ],
                    ],
                ],
                required: ["type", "rows"]
            ),
            objectSchema(
                properties: [
                    "type": ["type": "string", "enum": ["callout"]],
                    "tone": [
                        "type": "string",
                        "enum": AgentBlock.CalloutTone.allCases.map(\.rawValue),
                    ],
                    "text": [
                        "type": "string",
                        "maxLength": AgentBlocks.maxValueLength,
                    ],
                ],
                required: ["type", "tone", "text"]
            ),
        ],
    ] }

    /// Shared `project_dir` property schema for the pipeline tools (optional — defaults to the open
    /// project's pipeline dir when omitted).
    private static var projectDirProperty: [String: Any] { [
        "type": "string",
        "description": "The project's `pipeline/` data root. Omit to use the open project.",
    ] }

    /// An object schema whose only (optional) property is `project_dir`.
    private static func projectDirSchema() -> [String: Any] {
        objectSchema(properties: ["project_dir": projectDirProperty])
    }

    /// One line per non-color effect for apply_effect's description, generated from the registry.
    private static func effectCatalog() -> String {
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%g", v) }
        return EffectRegistry.all
            .filter { !$0.id.hasPrefix("color.") }
            .map { d in
                let params = d.params.map { p in
                    "\(p.key) (\(n(p.range.lowerBound))…\(n(p.range.upperBound))\(p.unit), default \(n(p.defaultValue)))"
                }.joined(separator: ", ")
                return "• \(d.id) — \(d.displayName): \(params.isEmpty ? "no params" : params)"
            }
            .joined(separator: "\n")
    }

    /// The `write_brief` input schema, built entirely from `BriefWriteContract` — enum options come
    /// from the engine `Brief` enums' `.allCases`, so this can never drift from the type by hand.
    private static func writeBriefSchema() -> [String: Any] {
        var properties: [String: [String: Any]] = [:]
        for field in BriefWriteContract.fields {
            properties[field.key] = field.schemaProperty
        }
        properties["project_dir"] = projectDirProperty
        properties["project_mode"]?["enum"] = BriefWriteContract.briefProjectModes + [Mode.generic.rawValue]
        return objectSchema(properties: properties, required: BriefWriteContract.requiredKeys)
    }

    // Messages API and MCP require an object at the top level; the per-action rules stay in anyOf.
    private static var markerSchema: [String: Any] {
        var schema = objectSchema(
            properties: [
                "action": ["type": "string", "enum": ["create", "update", "delete"]],
                "markerId": ["type": "string", "minLength": 1],
                "startFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame],
                "durationFrames": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame],
                "title": ["type": "string", "minLength": 1, "maxLength": TimelineMarker.maxTitleLength],
                "note": ["type": "string", "maxLength": TimelineMarker.maxNoteLength],
                "type": ["type": "string", "enum": TimelineMarker.Kind.allCases.map(\.rawValue) + ["none"]],
                "color": ["type": "string", "pattern": "^(?:automatic|#?(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8}))$", "description": "#RGB, #RRGGBB, #RRGGBBAA, or automatic (update only)."],
            ],
            required: ["action"]
        )
        schema["anyOf"] = [
            objectSchema(
                properties: [
                    "action": ["type": "string", "enum": ["create"]],
                    "startFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame],
                    "durationFrames": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame],
                    "title": ["type": "string", "minLength": 1, "maxLength": TimelineMarker.maxTitleLength],
                    "note": ["type": "string", "maxLength": TimelineMarker.maxNoteLength],
                    "type": ["type": "string", "enum": TimelineMarker.Kind.allCases.map(\.rawValue)],
                    "color": ["type": "string", "pattern": "^#?(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$", "description": "#RGB, #RRGGBB, or #RRGGBBAA."],
                ],
                required: ["action", "startFrame", "title"]
            ),
            objectSchema(
                properties: [
                    "action": ["type": "string", "enum": ["update"]],
                    "markerId": ["type": "string", "minLength": 1],
                    "startFrame": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame],
                    "durationFrames": ["type": "integer", "minimum": 0, "maximum": ToolIntegerArgument.maximumFrame],
                    "title": ["type": "string", "minLength": 1, "maxLength": TimelineMarker.maxTitleLength],
                    "note": ["type": "string", "maxLength": TimelineMarker.maxNoteLength],
                    "type": ["type": "string", "enum": TimelineMarker.Kind.allCases.map(\.rawValue) + ["none"]],
                    "color": ["type": "string", "pattern": "^(?:automatic|#?(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8}))$", "description": "#RGB, #RRGGBB, #RRGGBBAA, or automatic."],
                ],
                required: ["action", "markerId"]
            ),
            objectSchema(
                properties: [
                    "action": ["type": "string", "enum": ["delete"]],
                    "markerId": ["type": "string", "minLength": 1],
                ],
                required: ["action", "markerId"]
            ),
        ]
        return schema
    }

    private static var hiddenLettering: [String: Any] { ["type": "array", "minItems": 1, "maxItems": StoryContentClaim.maximumTexts,
        "items": ["type": "string", "minLength": 1],
        "description": "References images: planned texts this view cannot show, such as the sign of the street front seen from behind. Name each exactly as planned, the same in compile_prompt and generate_image. Never use it for a text the view does show."] }

    private static var imageVerdictSchema: [String: Any] {
        var checks: [String: [String: Any]] = [:]
        for check in ImageVerdictV1.Check.allCases {
            let outcomes = ImageVerdictV1.Outcome.allCases.filter { check != .subject || $0 != .notApplicable }
            checks[check.rawValue] = ["type": "string", "enum": outcomes.map(\.rawValue)]
        }
        checks[ImageVerdictV1.Check.depictedContent.rawValue]?["description"] = "What is written or pictured on it, letter by letter against depicts and expected. Lettering that is missing where its place is in view, misspelled, blank or invented is a mismatch. not_applicable only when nothing readable or pictured is planned, or hiddenLettering names all of it, and none is visible."
        checks[ImageVerdictV1.Check.background.rawValue]?["description"] = "Whether the background is the one the request asks for. An object, character or ensemble sheet stands on a plain, evenly lit background: a gradient, glow, scenery, or another color than requested is a mismatch. not_applicable only when the request asks for no particular background."
        return objectSchema(properties: [
            "media": ["type": "string", "description": "Asset ID of the generated image."],
            "observationReceipt": ["type": "string", "description": "Receipt returned by inspect_media for this exact image."],
            "kind": ["type": "string", "enum": ImageVerdictV1.Kind.allCases.map(\.rawValue)],
            "entityID": ["type": "string", "minLength": 1, "maxLength": 160, "description": "Character, ensemble, prop or location: the Bible entity ID you bind it to in write_bible. A state is its own entity. Omit for a look, sketch or image."],
            "name": ["type": "string", "minLength": 1, "maxLength": 160, "description": "The entity's Bible name, or what a look image sets, for example Night street light. Omit for a sketch or image."],
            "view": ["type": "string", "minLength": 1, "maxLength": 80, "description": "Character, ensemble, prop or location: the sheet view key you bind it to in write_bible, panorama for a location panorama, or the view a plain reference image shows. Omit for a look, sketch or image."],
            "referenceShotID": ["type": "string", "description": "Shot whose approved obligation this image serves. Omit only when no obligation names the entity."],
            "obligationID": ["type": "string", "description": "That shot's obligation ID."],
            "checks": objectSchema(properties: checks, required: ImageVerdictV1.Check.allCases.map(\.rawValue)),
            "observation": ["type": "string", "minLength": 1, "maxLength": 1_000, "description": "What the picture shows: subject and state, view, each panel, and on which side every one-sided detail sits."],
            "mismatch": ["type": "string", "minLength": 1, "maxLength": ImageVerdictV1.maximumMismatchLength, "description": "Exactly when a check is a mismatch: one short plain line for the user in the interface language, naming what differs."],
            "recommendation": ["type": "string", "minLength": 1, "maxLength": ImageVerdictV1.maximumMismatchLength, "description": "Only when every check matches and you still advise making the image again: one short plain reason for the user in the interface language, for example uneven outlines. The host marks the image with it and preselects it for Regenerate; the image stays usable. Omit it otherwise."],
            "hiddenLettering": ["type": "array", "minItems": 1, "items": ["type": "string", "minLength": 1], "description": "Sketches and frames: entries of lettering from inspect_media whose place is not in view in this picture, each exactly as returned. A place in view without its text is a mismatch, never hidden. Omit when every place is in view."],
        ], required: ["media", "observationReceipt", "kind", "checks", "observation"])
    }

    /// Steering entries; `cameraLine` admits the camera line of a compile without a planned shot.
    private static func promptSteering(description: String, cameraLine: Bool) -> [String: Any] {
        var properties: [String: Any] = [
            "axis": ["type": "string", "enum": PromptSteeringAxisV1.allCases.map(\.rawValue)],
            "reason": ["type": "string", "enum": PromptSteeringReasonV1.allCases.map(\.rawValue), "description": "canon: the canon says it in so many words; deliberate_look: the look needs exactly that control; failed_batch: a failed batch of this take showed the model doing that one thing against the canon."],
            "basis": ["type": "string", "minLength": 1, "description": "The canon line, the look decision or the failed batch the reason rests on, as one short sentence."],
        ]
        if cameraLine {
            properties["camera"] = ["type": "string", "description": "Axis camera only: the one camera line (position, height as a relation, viewing direction, moving or holding still)."]
        }
        return [
            "type": "array",
            "maxItems": PromptSteeringAxisV1.allCases.count,
            "description": description,
            "items": ["type": "object", "additionalProperties": false, "properties": properties, "required": ["axis", "reason", "basis"]],
        ]
    }

    private static func objectSchema(
        properties: [String: [String: Any]] = [:],
        required: [String] = []
    ) -> [String: Any] {
        var dict: [String: Any] = ["type": "object", "additionalProperties": false]
        if !properties.isEmpty {
            dict["properties"] = properties
        }
        if !required.isEmpty {
            dict["required"] = required
        }
        return dict
    }
}

extension AgentTool {
    var mcpSchemaValue: Value {
        Self.valueFromJSON(inputSchema)
    }

    private static func valueFromJSON(_ any: Any) -> Value {
        switch any {
        case let v as Value: return v
        case let s as String: return .string(s)
        case let b as Bool: return .bool(b)
        case let i as Int: return .int(i)
        case let d as Double: return .double(d)
        case let i as any BinaryInteger:
            return Int(exactly: i).map(Value.int) ?? .double(Double(i))
        case let f as any BinaryFloatingPoint: return .double(Double(f))
        case let n as NSNumber:
            return ToolIntegerArgument.exact(n).map(Value.int) ?? .double(n.doubleValue)
        case let arr as [Any]: return .array(arr.map(valueFromJSON))
        case let dict as [String: Any]:
            var out: [String: Value] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict { out[k] = valueFromJSON(v) }
            return .object(out)
        default: return .null
        }
    }
}

enum ToolArgsBridge {
    static func argsFromMCP(_ args: [String: Value]) -> [String: Any] {
        var out: [String: Any] = [:]
        out.reserveCapacity(args.count)
        for (k, v) in args { out[k] = anyFromValue(v) }
        return out
    }

    static func anyFromValue(_ v: Value) -> Any {
        switch v {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        case .data(_, let d): return d
        case .array(let arr): return arr.map(anyFromValue)
        case .object(let obj):
            var out: [String: Any] = [:]
            out.reserveCapacity(obj.count)
            for (k, v) in obj { out[k] = anyFromValue(v) }
            return out
        }
    }
}
