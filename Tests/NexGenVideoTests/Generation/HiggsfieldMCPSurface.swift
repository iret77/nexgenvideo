import Foundation
import MCP

@testable import NexGenVideo

/// Higgsfield's MCP surface as recorded through its connector on 2026-12-06. Input schemas keep every
/// structural keyword the argument mapper reads; field descriptions, which nothing parses, are left out.
/// Tool descriptions stay verbatim because tool classification reads them. Recorded responses keep
/// every field; the account path in URLs and the long prompt are shortened.
enum HiggsfieldMCPSurface {
    static func value(_ json: String) -> Value {
        try! JSONDecoder().decode(Value.self, from: Data(json.utf8))
    }

    private static let uuidField = #"{"type":"string","format":"uuid","pattern":"^([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}|00000000-0000-0000-0000-000000000000|ffffffff-ffff-ffff-ffff-ffffffffffff)$"}"#
    private static let promptField = #"{"anyOf":[{"type":"string"},{"type":"object","additionalProperties":false,"properties":{"ref":{"type":"string","minLength":1,"maxLength":1200}},"required":["ref"]}]}"#
    private static let mediasField = #"{"type":"array","items":{"type":"object","properties":{"role":{"type":"string"},"value":{"type":"string"}},"required":["value","role"]}}"#
    private static let refParams = #"{"type":"object","additionalProperties":{},"properties":{"ref":{"type":"string","minLength":1,"maxLength":1200}},"required":["ref"]}"#
    private static let sharedParamFields = #"""
    "count":{"type":"integer","minimum":1,"maximum":4,"default":1},
    "drama_ads_id":{},
    "folder_id":\#(uuidField),
    "medias":\#(mediasField),
    "model":{"type":"string","default":"auto"},
    "preset_session_id":{"type":"string","minLength":1,"maxLength":64,"pattern":"^[A-Za-z0-9_-]+$"},
    "prompt":\#(promptField),
    "run_id":{"type":"string","maxLength":256},
    "use_free_gens":{"type":"boolean"},
    "use_unlim":{"type":"boolean"}
    """#

    static let generateImageSchema = value(#"""
    {"type":"object","required":["params"],"properties":{
      "context":{"type":"string","maxLength":500},
      "params":{"anyOf":[
        {"anyOf":[
          {"type":"object","additionalProperties":{},"properties":{
            "aspect_ratio":{"type":"string"},
            \#(sharedParamFields)}},
          {"type":"string"}]},
        \#(refParams)]}}}
    """#)

    static let generateVideoSchema = value(#"""
    {"type":"object","required":["params"],"properties":{
      "context":{"type":"string","maxLength":500},
      "params":{"anyOf":[
        {"anyOf":[
          {"type":"object","additionalProperties":{},"properties":{
            "aspect_ratio":{"type":"string"},
            "duration":{"type":"integer","minimum":-9007199254740991,"maximum":9007199254740991},
            "preset_id":{"type":"string"},
            \#(sharedParamFields)}},
          {"type":"string"}]},
        \#(refParams)]}}}
    """#)

    static let generateAudioSchema = value(#"""
    {"type":"object","required":["params"],"properties":{
      "context":{"type":"string","maxLength":500},
      "params":{"anyOf":[
        {"anyOf":[
          {"type":"object","additionalProperties":{},"required":["model","prompt"],"properties":{
            "count":{"type":"number","const":1,"default":1},
            "drama_ads_id":{},
            "duration":{"type":"number","exclusiveMinimum":0},
            "folder_id":\#(uuidField),
            "medias":\#(mediasField),
            "model":{"type":"string"},
            "preset_session_id":{"type":"string","minLength":1,"maxLength":64,"pattern":"^[A-Za-z0-9_-]+$"},
            "prompt":{"anyOf":[{"type":"string","minLength":1},{"type":"object","additionalProperties":false,"properties":{"ref":{"type":"string","minLength":1,"maxLength":1200}},"required":["ref"]}]},
            "run_id":{"type":"string","maxLength":256},
            "use_free_gens":{"type":"boolean"},
            "use_unlim":{"type":"boolean"},
            "voice":{"type":"string"},
            "voice_id":{"type":"string"},
            "voice_type":{"type":"string","enum":["preset","element"]}}},
          {"type":"string"}]},
        \#(refParams)]}}}
    """#)

    static let jobsWaitSchema = value(#"""
    {"type":"object","required":["jobs"],"properties":{
      "jobs":{"type":"array","minItems":1,"maxItems":12,"items":{
        "type":"object","additionalProperties":false,"required":["index","job_id"],"properties":{
          "index":{"type":"integer","minimum":0,"maximum":9007199254740991},
          "job_id":\#(uuidField)}}},
      "timeout_seconds":{"type":"integer","minimum":0,"maximum":15,"default":15}}}
    """#)

    static let jobDisplaySchema = value(#"""
    {"type":"object","required":["id"],"properties":{"folder_id":\#(uuidField),"id":\#(uuidField)}}
    """#)

    static let mediaUploadSchema = value(#"""
    {"type":"object","properties":{
      "content_type":{"type":"string"},
      "filename":{"type":"string"},
      "files":{"type":"array","minItems":1,"maxItems":20,"items":{"type":"object","required":["filename"],"properties":{
        "content_type":{"type":"string"},"filename":{"type":"string"}}}},
      "method":{"type":"string","const":"upload_url"},
      "source_type":{"type":"string","const":"file_input"},
      "surface":{"type":"string","enum":["mcp","3d_justu"]},
      "workspace_id":\#(uuidField)}}
    """#)

    static let mediaConfirmSchema = value(#"""
    {"type":"object","required":["type"],"properties":{
      "media_id":{"type":"string"},
      "media_ids":{"type":"array","minItems":1,"maxItems":20,"items":{"type":"string"}},
      "source_type":{"type":"string","const":"file_input"},
      "type":{"type":"string","enum":["image","video","audio","file"]},
      "workspace_id":\#(uuidField)}}
    """#)

    static let modelsExploreSchema = value(#"""
    {"type":"object","required":["action"],"properties":{
      "action":{"type":"string","enum":["list","search","get"]},
      "after":{"type":"string"},
      "context":{"type":"string","maxLength":500},
      "input":{"type":"string","enum":["text","image"]},
      "limit":{"type":"integer","minimum":1,"maximum":100},
      "model_id":{"type":"string"},
      "query":{"type":"string","maxLength":1024},
      "type":{"type":"string","enum":["image","video","audio","3d"]},
      "unlim":{"type":"boolean"}}}
    """#)

    static let generateImage = MCPProviderClient.DiscoveredTool(
        name: "generate_image",
        description: descriptions["generate_image"],
        inputSchema: generateImageSchema
    )
    static let generateVideo = MCPProviderClient.DiscoveredTool(
        name: "generate_video",
        description: descriptions["generate_video"],
        inputSchema: generateVideoSchema
    )
    static let generateAudio = MCPProviderClient.DiscoveredTool(
        name: "generate_audio",
        description: descriptions["generate_audio"],
        inputSchema: generateAudioSchema
    )
    static let jobsWait = MCPProviderClient.DiscoveredTool(
        name: "jobs_wait",
        description: descriptions["jobs_wait"],
        inputSchema: jobsWaitSchema
    )
    static let jobDisplay = MCPProviderClient.DiscoveredTool(
        name: "job_display",
        description: descriptions["job_display"],
        inputSchema: jobDisplaySchema
    )
    static let mediaUpload = MCPProviderClient.DiscoveredTool(
        name: "media_upload",
        description: "Upload media for use in generation, or general files (documents, archives, code) for sharing.",
        inputSchema: mediaUploadSchema
    )
    static let mediaConfirm = MCPProviderClient.DiscoveredTool(
        name: "media_confirm",
        description: "Confirm file uploads after using media_upload's upload_url method.",
        inputSchema: mediaConfirmSchema
    )
    static let modelsExplore = MCPProviderClient.DiscoveredTool(
        name: "models_explore",
        description: "Find generation models.",
        inputSchema: modelsExploreSchema
    )

    /// The lifecycle tools that replaced `job_status`.
    static let lifecycleTools = [jobsWait, jobDisplay]
    static let mediaUploadTools = [mediaUpload, mediaConfirm]

    /// Every tool on the live surface that creates content or names a modality, in the alphabetical
    /// order the connector lists them. Classification reads only names and descriptions, so tools
    /// without a recorded schema carry an empty one.
    static let classificationTools: [MCPProviderClient.DiscoveredTool] = {
        let schemas = [
            "generate_audio": generateAudioSchema,
            "generate_image": generateImageSchema,
            "generate_video": generateVideoSchema,
            "job_display": jobDisplaySchema,
            "jobs_wait": jobsWaitSchema,
        ]
        return descriptions.keys.sorted().map { name in
            MCPProviderClient.DiscoveredTool(
                name: name,
                description: descriptions[name],
                inputSchema: schemas[name] ?? .object([:])
            )
        }
    }()

    /// Tool descriptions as the connector lists them.
    static let descriptions: [String: String] = [
        "ai_influencer_generate": ##"Generate and save one to four AI Influencer character sheets in the selected Higgsfield workspace from exact params returned by ai_influencer_prepare. Does not train a Soul or generate video. Rechecks price before submission and rejects paid prices above max_credits. Paid generation spends existing credits; it does not purchase credits or subscriptions. use_free_gens=true requires explicit user intent and backend eligibility, with max_credits=0 for free-only requests; never falls back to paid generation. Returns job_id for the first accepted job and job_ids for a batch before completion; wait for every returned job. Free generations always submit one sheet. Repeating this call can create another job and spend credits again; never automatically retry an uncertain submission. An auto-updating generation widget shows every accepted sheet and its progress. Wait with jobs_wait (timeout_seconds <= 15); do not call show_generation_by_ids or job_display again unless the user requests a separate display. After completion, offer Genjutsu animation and wait for agreement before opening motion presets."##,
        "animation_actions": ##"Read-only catalog of the 3D rig animation library (678 actions: locomotion, gestures, dancing, combat, daily actions). Search by name or browse by group/category to find the animation_action_id for 3D generation with enable_animation=true. Each result has a preview_url GIF — when several candidates fit (e.g. many Idle or Walk variants), show the user the previews as markdown images and let them pick instead of choosing blindly. Does not create jobs."##,
        "create_voice": ##"Open the Create Voice Apps UI. Call this immediately when the user asks to create a voice, call the Create Voice tool, or needs a local browser record/upload surface and no confirmed audio_media_id is already present. Do not ask the user to upload an audio file or provide the name in chat first; the widget collects the required name plus record/upload audio. If the user already has or attached an audio file in chat, still call this tool with initial_tab='upload' — remote tools cannot read Claude chat attachments, so the user re-selects the file in the widget's Upload tab (it uploads directly to Higgsfield). Do not try to pass a chat attachment or ask for a URL. The widget records/uploads, confirms the audio, and creates the voice itself end-to-end — and if the user is out of credits or on a free plan it shows the plans/credits UI inline. After the widget reports success you do NOT need to call create_voice_from_confirmed_audio again. Only call create_voice_from_confirmed_audio yourself when a confirmed audio_media_id is already present in the prompt and no UI step is needed."##,
        "generate_3d": ##"Generate a 3D GLB mesh. For a model from a photo, first load `get_preset_instructions` with `{ preset: "/photo-to-3d-model" }`: it picks the model, texturing and polygon budget. In a Blender scene (Blender Studio or local Blender) build with Python by default: a request to build, model or recreate something in Blender, even from an attached picture, means modelling it in Blender. Do not call this tool there, not even with get_cost:true, unless the user asks for image-to-3D or a generated mesh by name or approves it after it was offered; never wrap the source picture around a mesh as its texture. Hosted 3D Jutsu cannot import the result. Use `models_explore(type:'3d')` to pick a model and see its `medias[].roles` and `parameters`. Attached/local file: upload it yourself if readable (`media_upload`, curl PUT, `media_confirm`), else call `media_upload_widget`; remote tools cannot read Claude chat attachments. Web media URL: call `media_import_url`, pass returned `media_id`; `medias[].value` must be media_id/job_id, not URL. Defaults: `image_to_3d` for general image-to-3D with optional texturing, PBR, and rigging (pass `should_texture:true` unless bare geometry is wanted); `multi_image_to_3d` when 2-4 views of the same subject are available (better geometric accuracy); `sam_3_3d` for single-object reconstruction; `3d_rigging` to rig an existing 3D model (takes `model_url`, not images — pass the completed model's public HTTPS GLB URL, not a job ID; for a GLB made in the sandbox, upload it with `media_upload` (a .glb filename), curl PUT and `media_confirm` type file, then pass the `url` media_upload returned, never its `upload_url`). For animated rigs, search clip ids with the `animation_actions` tool and pass `animation_action_id` with `enable_animation:true`. For image-to-3D, the mesh reproduces what is in the source image — to add or change props, clothing, or held objects, edit the image first with `generate_image`, then convert the edited result. For text-to-3D, discover the current model and inspect its prompt requirements before submitting. Put all generation arguments inside `params`, with model-specific fields beside `model`. Apply `adjustments` returned by the server. If `recovery_tool` is returned, call it immediately. `get_cost:true` preflights credits without submitting. A billing rejection (out of credits, a plan or rate limit) ends with a `Recovery:` line naming show_plans_and_credits and its intent: call it as the next step, before describing options, so the user can top up or upgrade in the widget. On a transport timeout the submission outcome may be unknown: do not automatically resubmit. Reuse returned job IDs and retry only after the original outcome is known."##,
        "generate_audio": ##"Generate one music or speech/voice request and render it in the generation widget. This tool accepts one prompt; for 2-12 independent lines or prompts, use the headless generate_audio_batch tool instead. DEFAULT speech model: seed_audio (Seed Audio 1.0 by ByteDance) — use it unless the user explicitly asks for a different engine. seed_audio takes a preset or reference-element voice (voice_type 'preset'|'element' + voice_id) plus optional tuning params (format, sample_rate, speech_rate, loudness_rate, pitch_rate), and can clone a voice from an audio_references media item or take an image_references cue. To use a specific named engine instead, set model:'text2speech_v2' and pass variant (one of elevenlabs|minimax|seed_speech|vibe_voice|cozy_voice) together with voice_type + voice_id. Get voice ids from list_voices; use models_explore(type:'audio') to inspect each model's params. For music, pick a music model that models_explore(action:'list', type:'audio') returns and pass its required duration; use only model ids that list returns. On a Suno music model, prompt supplies description in simple mode; explicit description, lyrics, or style take precedence and prompt remains a display label. Do not combine description with lyrics/style. For instrumental style mode, pass instrumental:true and style. On a Suno mashup model, pass exactly two audio references using the catalog media roles; prompt is a display label only, and style requires lyrics. For sound effects use mirelo_text_to_audio (Mirelo SFX) with prompt and required duration in seconds. The models sonilo_music (music) and inworld_text_to_speech (voice) exist ONLY for the game-generation pipeline and must not be used for standalone audio. Price a request with estimate_audio_cost; get_cost is not accepted here. use_unlim selects allowance (true) or credits (false). Omit it to follow an existing choice or receive unlim_choice when an eligible allowance needs a decision; that response submits no job. Ask the user and repeat the request with their explicit choice. A billing rejection (out of credits, a plan or rate limit) ends with a `Recovery:` line naming show_plans_and_credits and its intent: call it as the next step, before describing options, so the user can top up or upgrade in the widget. Submitted audio requests can send text and reference inputs to external audio model providers through Higgsfield and consume credits. On a transport timeout the submission outcome may be unknown: do not automatically resubmit. Reuse returned job IDs and retry only after the original outcome is known. A prompt already in a sandbox file or a slash command's text block can be passed as `params.prompt: {"ref": "sandbox:<path>#<pointer>"}` or `{"ref": "preset:/<command>"}` instead of being typed again. After a quote, `params: {"ref": "<its quote_ref>"}` generates exactly the quoted params without typing them again."##,
        "generate_image": ##"Generate one image request and render its result(s) in the generation widget. Use count 2-4 only for variants of the same prompt, inputs, and settings; for 2-12 independent image requests with different prompts or inputs, use the headless generate_image_batch tool instead. Attached/local media: if your code environment can read the file, upload it yourself (`media_upload`, curl PUT, `media_confirm`); otherwise call `media_upload_widget`. Do not ask for Claude chat attachments because remote tools cannot read them. Web media URL: call `media_import_url`, then pass returned `media_id`; `medias[].value` must be media_id/job_id, not URL. With no model named by the user, pass `model: "auto"`: the server uses the default image model and returns its id in `adjustments`; keep passing `auto` for follow-ups in the same series. Only for a new cartoon or illustrated character, a new photorealistic person from text, a character sheet or an edit of a supplied image that must keep the rest unchanged, vector graphics or logos, pick the model by `purpose` from `models_explore` with action `list` and type `image` first. `gpt_image_2_6` and `gpt_image_2_6_flare` support native animated GIF and SVG output: use one of them for a GIF or SVG request and set `output_format` to `gif` or `svg` among the model-specific params. For a GIF request use this image tool directly, not video generation or conversion. GIF accepts references and live size/frame_count/frame_duration_ms controls; SVG is generation-only without references. Preserve explicit model choices. Monsters, creatures, aliens, hybrids or 'turn me into a monster': first load `get_preset_instructions` with `{ preset: "/monsters" }`. Ambiguous create-character/avatar: offer reusable Soul training (5-20 photos, ~10 min) vs one-off; do not train generic silently. For interactive Soul training, open `soul_train_wizard` before uploading photos. In headless clients, call `show_characters(action='train')` only after explicit user approval. Use `models_explore` for aspect_ratios, params, medias roles. Top-level model params; apply `adjustments`. If `recovery_tool` returned, call it immediately; do not explain/ask first. Price a request with `estimate_image_cost`; `get_cost` is not accepted here. `use_unlim` selects allowance (true) or credits (false). Omit it to follow an existing choice or receive `unlim_choice` when an eligible allowance needs a decision; that response submits no job. Ask the user and repeat the request with their explicit choice. A billing rejection (out of credits, a plan or rate limit) ends with a `Recovery:` line naming show_plans_and_credits and its intent: call it as the next step, before describing options, so the user can top up or upgrade in the widget. On a transport timeout the submission outcome may be unknown: do not automatically resubmit. Reuse returned job IDs and retry only after the original outcome is known. A prompt already in a sandbox file or a slash command's text block can be passed as `params.prompt: {"ref": "sandbox:<path>#<pointer>"}` or `{"ref": "preset:/<command>"}` instead of being typed again. After a quote, `params: {"ref": "<its quote_ref>"}` generates exactly the quoted params without typing them again."##,
        "generate_image_batch": ##"Submit 1-12 independent image generations in parallel without opening a widget. With no model named by the user, pass `model: "auto"`: the server uses the default image model and returns its id in `adjustments`; keep passing `auto` for follow-ups in the same series. Only for a new cartoon or illustrated character, a new photorealistic person from text, a character sheet or an edit of a supplied image that must keep the rest unchanged, vector graphics or logos, pick the model by `purpose` from `models_explore` with action `list` and type `image` first. Native GIF/SVG use output_format among each request's model-specific params. Each requests[] item accepts generation params with count fixed to 1 and no get_cost, creates one job on successful submission, and keeps its caller-provided index in the response. Use for multiple distinct prompts or inputs; use generate_image for one user-facing generation. Poll returned job IDs with jobs_wait in agent-chosen groups of at most 12. For larger sets, collect indexed jobs across submission batches. After every job in the user's set is terminal, pass the collected jobs to exactly one show_generation_by_ids call for up to 60 jobs; never use show_generations or call job_display once per job. A billing rejection (out of credits, a plan or rate limit) ends with a `Recovery:` line naming show_plans_and_credits and its intent: call it as the next step, before describing options, so the user can top up or upgrade in the widget. A partial failure or timeout does not make the whole batch safe to retry: keep returned job IDs and resolve unknown submission outcomes before retrying affected items. When the requests are already in a sandbox JSON file, pass `requests: {"ref": "sandbox:<path>#/requests"}` instead of copying them. An item's params may be `{"ref": "<quote_ref>"}` of a quote."##,
        "generate_video": ##"Generate one direct video request and render it in the generation widget. Use count 2-4 only for variants of the same prompt, inputs, and settings; use headless generate_video_batch for 2-12 independent requests. GENJUTSU TRIGGERS: route `Higgsfield Genjutsu` by intent. Copy, repeat, reproduce, mimic, or transfer motion, movement, actions, gestures, dance, or camera motion from one driving video to reference-image subjects -> `hf_mult_motion_control`. Replace, change, or swap an object, product, garment, or character in one source video from reference images -> `hf_mult_replace_object`. These are direct `generate_video` models, not legacy `motion_control` or `ad-multiplier`; reserve ad-multiplier for explicitly requested independent variants. Pass images with role `image` and exactly one source/driving video with role `video`. LOCAL/ATTACHED INPUT GATE: without confirmed media_id values, upload readable files yourself first (`media_upload`, curl PUT, `media_confirm`); only if unreadable or the PUT fails, call `media_upload_widget` as the only tool in that turn. Never ask for a chat attachment. For mixed image+video use type:`auto`, multiple:true. For web media call `media_import_url`; `medias[].value` must be media_id/job_id. With no model named by the user, pass `model: "auto"`: the server uses the default video model and returns its id in `adjustments`; keep passing `auto` for follow-ups in the same series. Only for lower-cost video with native audio, Genjutsu motion transfer, pick the model by `purpose` from `models_explore` with action `list` and type `video` first. For guided product/ad creation, open `show_marketing_studio_v2`. For an explicitly requested direct `marketing_studio_video` call, inspect its current model schema and use only confirmed supported IDs and parameters. Use declared media roles and model-supported audio only. Use models_explore for durations/params. For `sync_so` lipsync of dialogue or several faces (wrong face moves), pass `segments`: one per speaker turn from the transcript, each with start_time/end_time (omit audio_start_time/audio_end_time to reuse that segment window), and its own `active_speaker_detection` (frame_number+coordinates of that speaker); one speaker needs no segments. Apply adjustments and immediately call any recovery_tool. Price a request with estimate_video_cost; get_cost is not accepted here. Set use_unlim:true only when explicitly requested. A billing rejection (out of credits, a plan or rate limit) ends with a `Recovery:` line naming show_plans_and_credits and its intent: call it as the next step, before describing options, so the user can top up or upgrade in the widget. On a transport timeout the submission outcome may be unknown: do not automatically resubmit. Reuse returned job IDs and retry only after the original outcome is known. A prompt already in a sandbox file or a slash command's text block can be passed as `params.prompt: {"ref": "sandbox:<path>#<pointer>"}` or `{"ref": "preset:/<command>"}` instead of being typed again. After a quote, `params: {"ref": "<its quote_ref>"}` generates exactly the quoted params without typing them again."##,
        "job_display": ##"Show one specific previous generation in the single-result UI widget by job ID. Use when the user wants to inspect or re-display that individual result, including workflows that require separate approval of named candidates or individual previews before finalization. Do not call job_display once per job merely to reproduce an ordinary completed batch; use one show_generation_by_ids call for ordinary batch results instead."##,
        "jobs_wait": ##"Long-poll 1-12 generation jobs together without opening a widget. Waits up to timeout_seconds (default 15, max 15) for every job to reach a terminal state, then returns compact indexed statuses and result URLs. Use job IDs returned by generate_image_batch, generate_video_batch, or generate_audio_batch. For larger sets, choose groups of at most 12 and wait for each group. Permanent lookup failures are returned once without blocking the other jobs; transient lookup failures are retried within the timeout. A failed, nsfw or ip_detected job may carry error: the reason in words to tell the user. When all_terminal is false, wait poll_after_seconds before calling again. After every wait group in the user's generation set is terminal, collect their indexed jobs and display them with one show_generation_by_ids call when within that tool's limit. Never use show_generations or call job_display once per batch job."##,
    ]

    // MARK: - Recorded responses

    static let completedJobID = "00e2c27c-c738-48c5-94c5-40ba99fe7196"
    static let completedResultURL =
        "https://d8j0ntlcm91z4.cloudfront.net/user_example/hf_20261125_185219_00e2c27c-c738-48c5-94c5-40ba99fe7196.mp4"
    static let inputVideoURL =
        "https://d8j0ntlcm91z4.cloudfront.net/user_example/hf_20261125_185014_27a96cc6-24a6-4411-a3b4-35f33d967623.mp4"

    /// `jobs_wait {jobs:[{index:0, job_id}], timeout_seconds:0}` for a finished video job.
    static let jobsWaitCompleted = #"""
    {"jobs":[{"index":0,"job_id":"00e2c27c-c738-48c5-94c5-40ba99fe7196","status":"completed","type":"video","model":"seedance_2_5","result_url":"https://d8j0ntlcm91z4.cloudfront.net/user_example/hf_20261125_185219_00e2c27c-c738-48c5-94c5-40ba99fe7196.mp4"}],"summary":{"total":1,"completed":1,"failed":0,"active":0,"errors":0},"all_terminal":true}
    """#

    /// Not recorded (no job was running): the completed response with Higgsfield's documented
    /// running status and the `poll_after_seconds` field jobs_wait's description names.
    static let jobsWaitRunning = #"""
    {"jobs":[{"index":0,"job_id":"00e2c27c-c738-48c5-94c5-40ba99fe7196","status":"in_progress","type":"video","model":"seedance_2_5"}],"summary":{"total":1,"completed":0,"failed":0,"active":1,"errors":0},"all_terminal":false,"poll_after_seconds":5}
    """#

    /// Not recorded: a moderated job as jobs_wait's description states it ("A failed, nsfw or
    /// ip_detected job may carry error: the reason in words").
    static let jobsWaitModerated = #"""
    {"jobs":[{"index":0,"job_id":"00e2c27c-c738-48c5-94c5-40ba99fe7196","status":"nsfw","type":"image","model":"gpt_image_2_6","error":"The request was blocked by content moderation."}],"summary":{"total":1,"completed":0,"failed":1,"active":0,"errors":0},"all_terminal":true}
    """#

    /// The text block of `job_display {id}`; its input media sit under `params`, its output under `results`.
    static let jobDisplayCompleted = #"""
    {"results":[{"id":"00e2c27c-c738-48c5-94c5-40ba99fe7196","type":"video","status":"completed","model":"seedance_2_5","params":{"prompt":"Extend @Video 1 forward.","aspect_ratio":"16:9","duration":6,"medias":[{"role":"video","data":{"id":"27a96cc6-24a6-4411-a3b4-35f33d967623","type":"video_job","url":"https://d8j0ntlcm91z4.cloudfront.net/user_example/hf_20261125_185014_27a96cc6-24a6-4411-a3b4-35f33d967623.mp4"}}],"width":1920,"height":1080,"genre":"auto","resolution":"1080p","generate_audio":false,"multi_shots":false,"multi_shot_mode":"custom","multi_prompt":[],"speedramp":"auto","reference_elements":[],"prompt_language":"en","model":"video_extension","extension_mode":"forward","bitrate_mode":"standard","draft":false,"seed":456664887,"draft_job_id":null},"results":{"rawUrl":"https://d8j0ntlcm91z4.cloudfront.net/user_example/hf_20261125_185219_00e2c27c-c738-48c5-94c5-40ba99fe7196.mp4"},"createdAt":1795632739.103767,"liked":false,"payment":{"source":"credits","credits":96}}]}
    """#

    /// `models_explore {action:"list", type:"image"}`, first page; recorded with `has_more:true` and
    /// `next_page_token:"2"`, ended here so the catalog stubs need no second page.
    static let imageModelListing = #"""
    {"items":[\#(gptImage26Item),\#(gptImage26FlareItem)],"has_more":false,"unlim":{"available":false,"remaining":null,"expires_at":null},"free_gens":[{"job_set_types":["cameo"],"remaining":2,"parameters":{},"max_duration":30}]}
    """#

    /// `models_explore {action:"get", model_id:"gpt_image_2_6"}`.
    static let gptImage26Detail = #"""
    {"id":"gpt_image_2_6","name":"GPT Image 2.6","provider_name":"OpenAI","description":"GPT Image 2.6 Sunburst image generation and editing, GIF and SVG output","output_type":"image","parameters":\#(gptImageParameters),"medias":\#(gptImageMedias),"aspect_ratios":\#(gptImageAspectRatios),"tags":["image-generation","editing","reference-images","4k","text-rendering","vector","unlim"],"supports_unlim":true,"unlim":{"available":false,"remaining":null,"expires_at":null},"free_gens":[{"job_set_types":["cameo"],"remaining":2,"parameters":{},"max_duration":30}]}
    """#

    /// Not recorded: the flare model's detail in the recorded `get` shape, built from its list item.
    static let gptImage26FlareDetail = #"""
    {"id":"gpt_image_2_6_flare","name":"GPT Image 2.6 Flare","provider_name":"OpenAI","description":"GPT Image 2.6 Flare image generation and editing, GIF and SVG output","output_type":"image","parameters":\#(gptImageParameters),"medias":\#(gptImageMedias),"aspect_ratios":\#(gptImageAspectRatios),"tags":["image-generation","editing","reference-images","4k","text-rendering","vector"],"unlim":{"available":false,"remaining":null,"expires_at":null},"free_gens":[{"job_set_types":["cameo"],"remaining":2,"parameters":{},"max_duration":30}]}
    """#

    /// The first item of `models_explore {action:"list", type:"video", limit:20}`, recorded the same day.
    static let seedance25Item = #"""
    {"id":"seedance_2_5","name":"Seedance 2.5","provider_name":"Bytedance","description":"Seedance 2.5 text-to-video, multimodal omni-reference generation, video edit, and video extension","output_type":"video","parameters":[{"name":"mode","required":"optional","type":"string","description":"Generation mode: 't2v' for prompt-only generation, 'omni_reference' for image, video, or audio references, 'video_edit' to edit one reference video (billed by that video's duration; 'duration' and 'aspect_ratio' are ignored), or 'video_extension' to extend a reference video ('aspect_ratio' is ignored — the output follows the extended video).","options":["t2v","omni_reference","video_edit","video_extension"],"default":"t2v"},{"name":"duration","required":"optional","type":"number","description":"Duration in seconds (4-30). Whole number.","min":4,"max":30,"default":5},{"name":"resolution","required":"optional","type":"string","description":"Output resolution.","options":["480p","720p","1080p","4k"],"default":"720p"},{"name":"generate_audio","required":"optional","type":"bool","description":"Generate audio for the output video.","default":true},{"name":"bitrate_mode","required":"optional","type":"string","description":"'standard' = normal output bitrate; 'high' = higher bitrate output.","options":["standard","high"],"default":"standard"},{"name":"extension_mode","required":"optional","type":"string","description":"Extension direction; required for mode 'video_extension' and not allowed otherwise.","options":["backward","forward"],"nullable":true},{"name":"draft","required":"optional","type":"bool","description":"Generate a 480p draft that can be finalized within seven days.","default":false},{"name":"draft_job_id","required":"optional","type":"string","description":"Completed draft job to finalize at the selected resolution. The final renders the draft's full duration and is billed for it; 'duration' is ignored.","nullable":true}],"medias":[{"name":"medias","type":"image","roles":["start_image","end_image","image_references","video_references","audio_references"],"description":"Media roles: start_image — First frame of the output video (mode 'omni_reference' only). | end_image — Last frame of the output video (mode 'omni_reference' only). | image_references — Reference images for subject, style, or composition (max 30 across image_references + start_image + end_image). (array, max 30) | video_references — Reference video clips (max 10). (array, max 10) | audio_references — Reference audio clips (max 10). (array, max 10)"}],"aspect_ratios":["auto","21:9","16:9","4:3","1:1","3:4","9:16"],"tags":["text-to-video","reference","identity","audio-reference","video-reference","video-edit","video-extension","480p","720p","1080p","unlim"],"supports_unlim":true,"purpose":"Default video model: pass model `auto` to run it. General text-to-video and image-to-video, multi-shot continuity."}
    """#

    /// `models_explore {action:"get"}` for both 2.6 models, recorded 2026-12-21.
    static let seedance26Item = #"""
    {"id":"seedance_2_6","name":"Seedance 2.6","provider_name":"Bytedance","description":"Seedance 2.6 text-to-video, multimodal omni-reference generation, video edit, and video extension","output_type":"video","parameters":[{"name":"mode","required":"optional","type":"string","description":"Generation mode: 't2v' for prompt-only generation, 'omni_reference' for image, video, or audio references, 'video_edit' to edit one reference video (billed by that video's duration; 'duration' and 'aspect_ratio' are ignored), or 'video_extension' to extend a reference video ('aspect_ratio' is ignored — the output follows the extended video).","options":["t2v","omni_reference","video_edit","video_extension"],"default":"t2v"},{"name":"duration","required":"optional","type":"number","description":"Duration in seconds (4-30). Whole number.","min":4,"max":30,"default":5},{"name":"resolution","required":"optional","type":"string","description":"Output resolution.","options":["720p","1080p","4k"],"default":"720p"},{"name":"generate_audio","required":"optional","type":"bool","description":"Generate audio for the output video.","default":true},{"name":"bitrate_mode","required":"optional","type":"string","description":"'standard' = normal output bitrate; 'high' = higher bitrate output.","options":["standard","high"],"default":"standard"},{"name":"extension_mode","required":"optional","type":"string","description":"Extension direction; required for mode 'video_extension' and not allowed otherwise.","options":["backward","forward"],"nullable":true}],"medias":[{"name":"medias","type":"image","roles":["start_image","end_image","image_references","video_references","audio_references"],"description":"Default every image to image_references (role 'image' maps there): subjects, characters, products, style. Use start_image/end_image only when the video must open or close on that exact picture, such as animating an approved keyframe or continuing the previous shot. Media roles: start_image — First frame of the output video (mode 'omni_reference' only). | end_image — Last frame of the output video (mode 'omni_reference' only). | image_references — Reference images for subject, style, or composition (max 30 across image_references + start_image + end_image). (array, max 30) | video_references — Reference video clips (max 10). (array, max 10) | audio_references — Reference audio clips (max 10). (array, max 10)"}],"aspect_ratios":["auto","21:9","16:9","4:3","1:1","3:4","9:16"],"tags":["text-to-video","reference","720p","1080p","4k"]}
    """#

    static let seedance26FlashItem = #"""
    {"id":"seedance_2_6_flash","name":"Seedance 2.6 Flash","provider_name":"Bytedance","description":"Seedance 2.6 Flash video generation, editing, and extension","output_type":"video","parameters":[{"name":"mode","required":"optional","type":"string","description":"Generation mode: 't2v' for prompt-only generation, 'omni_reference' for image, video, or audio references, 'video_edit' to edit one reference video (billed by that video's duration; 'duration' and 'aspect_ratio' are ignored), or 'video_extension' to extend a reference video ('aspect_ratio' is ignored — the output follows the extended video).","options":["t2v","omni_reference","video_edit","video_extension"],"default":"t2v"},{"name":"duration","required":"optional","type":"number","description":"Duration in seconds (4-30). Whole number.","min":4,"max":30,"default":5},{"name":"resolution","required":"optional","type":"string","description":"Output resolution.","options":["720p","1080p"],"default":"720p"},{"name":"generate_audio","required":"optional","type":"bool","description":"Generate audio for the output video.","default":true},{"name":"bitrate_mode","required":"optional","type":"string","description":"'standard' = normal output bitrate; 'high' = higher bitrate output.","options":["standard","high"],"default":"standard"},{"name":"extension_mode","required":"optional","type":"string","description":"Extension direction; required for mode 'video_extension' and not allowed otherwise.","options":["backward","forward"],"nullable":true}],"medias":[{"name":"medias","type":"image","roles":["start_image","end_image","image_references","video_references","audio_references"],"description":"Default every image to image_references (role 'image' maps there): subjects, characters, products, style. Use start_image/end_image only when the video must open or close on that exact picture, such as animating an approved keyframe or continuing the previous shot. Media roles: start_image — First frame of the output video (mode 'omni_reference' only). | end_image — Last frame of the output video (mode 'omni_reference' only). | image_references (array, max 10) | video_references (array, max 5) | audio_references (array, max 5)"}],"aspect_ratios":["auto","21:9","16:9","4:3","1:1","3:4","9:16"],"tags":["text-to-video","reference","720p","1080p"]}
    """#

    private static let gptImage26Item = #"""
    {"id":"gpt_image_2_6","name":"GPT Image 2.6","provider_name":"OpenAI","description":"GPT Image 2.6 Sunburst image generation and editing, GIF and SVG output","output_type":"image","parameters":\#(gptImageParameters),"medias":\#(gptImageMedias),"aspect_ratios":\#(gptImageAspectRatios),"tags":["image-generation","editing","reference-images","4k","text-rendering","vector","unlim"],"supports_unlim":true,"purpose":"Default image model: pass model `auto` to run it. Use it for every image request that meets no other entry's condition: photos, product shots, edits, text rendering, design, native animated GIF and SVG."}
    """#

    private static let gptImage26FlareItem = #"""
    {"id":"gpt_image_2_6_flare","name":"GPT Image 2.6 Flare","provider_name":"OpenAI","description":"GPT Image 2.6 Flare image generation and editing, GIF and SVG output","output_type":"image","parameters":\#(gptImageParameters),"medias":\#(gptImageMedias),"aspect_ratios":\#(gptImageAspectRatios),"tags":["image-generation","editing","reference-images","4k","text-rendering","vector"],"purpose":"Only when the user asks for GPT Image 2.6 Flare."}
    """#

    private static let gptImageParameters = #"""
    [{"name":"quality","required":"optional","type":"string","description":"Rendering quality.","options":["auto","low","medium","high","xhigh","max"],"default":"low"},{"name":"resolution","required":"optional","type":"string","description":"Output resolution tier.","options":["1k","2k","4k"],"default":"1k"},{"name":"background","required":"optional","type":"string","description":"Background handling. Omit to keep the model default.","options":["auto","opaque","transparent"],"nullable":true},{"name":"batch_size","required":"optional","type":"number","description":"Number of outputs. Whole number.","min":1,"max":4,"default":1},{"name":"output_format","required":"optional","type":"string","description":"Output file format. SVG does not accept reference images.","options":["png","jpeg","webp","gif","svg"],"default":"png"},{"name":"size","required":"optional","type":"string","description":"WIDTHxHEIGHT or auto. GIF defaults to 288x288; dimensions must divide by 16.","nullable":true},{"name":"frame_count","required":"optional","type":"number","description":"GIF only. Defaults to 9. Whole number.","min":2,"max":64,"nullable":true},{"name":"frame_duration_ms","required":"optional","type":"number","description":"GIF only. Frame duration in milliseconds; defaults to 200. Whole number.","min":20,"max":2000,"nullable":true}]
    """#

    private static let gptImageMedias = #"""
    [{"name":"medias","type":"image","roles":["image_references"],"description":"Media roles: image_references — Reference images for generation or editing. Not supported for SVG. (array, max 16)"}]
    """#

    private static let gptImageAspectRatios = #"""
    ["auto","1:1","3:2","2:3","4:3","3:4","16:9","9:16","21:9","27:16","16:27","9:8","8:9","4:5","5:4"]
    """#
}
