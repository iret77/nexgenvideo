import Foundation

/// Human copy for tool runs in the transcript. Raw tool names
/// (`mcp__nexgen__get_project_state`) are IT-speak — the row says what the agent
/// is DOING; the raw name stays available in the expanded detail. Unknown tools
/// fall back to the de-prefixed, de-snaked name.
enum ToolRunPresentation {

    static func label(for rawName: String) -> String {
        let name = stripped(rawName)
        if let known = labels[name] { return known }
        return name.replacingOccurrences(of: "_", with: " ").capitalizedFirst
    }

    static func label(for rawName: String, inputJSON: String) -> String {
        guard let data = inputJSON.data(using: .utf8),
              let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return label(for: rawName)
        }
        let name = stripped(rawName)
        let path = ["file_path", "path", "source_path", "artifact_path"].compactMap { input[$0] as? String }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let object = path.map { URL(fileURLWithPath: $0).lastPathComponent }
            ?? ["title", "name", "shot_id", "phase", "model"].compactMap { key in (input[key] as? String).flatMap { shown($0, for: key) } }
                .first
        guard let object else { return label(for: rawName) }
        let action = switch name {
        case "Read": String(localized: "Reading")
        case "Write": String(localized: "Writing")
        case "Edit": String(localized: "Editing")
        default: label(for: rawName)
        }
        return "\(action) · \(object)"
    }

    /// A value as the user knows it; nil for one that is only an identifier.
    private static func shown(_ value: String, for key: String) -> String? {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if key == "phase" { return PhaseDisplay.label(value) }
        if key == "title" || key == "name" { return value }
        return value.contains("_") || value.contains("/") ? nil : value
    }

    /// The tool's base name regardless of transport (`mcp__nexgen__show_blocks` and
    /// `show_blocks` are the same tool to the transcript).
    static func baseName(for rawName: String) -> String {
        stripped(rawName)
    }

    /// `mcp__<server>__<tool>` → `<tool>`
    private static func stripped(_ raw: String) -> String {
        guard raw.hasPrefix("mcp__") else { return raw }
        let rest = raw.dropFirst("mcp__".count)
        guard let sep = rest.range(of: "__") else { return String(rest) }
        return String(rest[sep.upperBound...])
    }

    private static let labels: [String: String] = [
        // Timeline & editing
        "get_timeline": "Reading the timeline",
        "inspect_timeline": "Inspecting the timeline",
        "add_clips": "Placing clips on the timeline",
        "insert_clips": "Inserting clips",
        "remove_clips": "Removing clips",
        "remove_tracks": "Removing tracks",
        "reorder_track": "Reordering a track",
        "move_clips": "Moving clips",
        "set_clip_properties": "Adjusting clip properties",
        "set_keyframes": "Setting keyframes",
        "split_clip": "Splitting a clip",
        "ripple_trim": "Ripple trimming a clip",
        "slip_clip": "Slipping a clip",
        "ripple_delete_ranges": "Closing gaps in the cut",
        "remove_words": "Cutting words from speech",
        "propose_caption_revision": "Preparing caption and speech changes",
        "sync_audio": "Synchronizing clips",
        "undo": "Undoing the last edit",
        "add_texts": "Adding titles",
        "add_captions": "Adding captions",
        "export_project": "Exporting the project",
        "apply_color": "Grading color",
        "inspect_color": "Inspecting color",
        "apply_effect": "Applying an effect",
        // Media library
        "get_media": "Reading the media library",
        "inspect_media": "Inspecting media",
        "search_media": "Searching media",
        "import_media": "Importing media",
        "get_transcript": "Reading the transcript",
        "list_folders": "Listing folders",
        "create_folder": "Creating a folder",
        "move_to_folder": "Organizing media",
        "rename_media": "Renaming media",
        "rename_folder": "Renaming a folder",
        "delete_media": "Deleting media",
        "delete_folder": "Deleting a folder",
        // Dialog & generation
        "show_dialog": "Asking for your direction",
        "show_blocks": "Preparing a report",
        "show_result_summary": "Summarizing the result",
        "record_prompt_technique": "Recording prompt settings",
        "record_story_variants": "Recording story variants",
        "record_image_verdict": "Checking generated images",
        "compile_prompt": "Compiling the prompt",
        "generate_video": "Generating video",
        "generate_image": "Generating an image",
        "generate_audio": "Generating audio",
        "upscale_media": "Upscaling media",
        "list_models": "Listing generation models",
        "propose_model": "Asking which model to use",
        "get_production_knowledge": "Reading production guidance",
        "resolve_model": "Choosing the right model",
        // Production pipeline
        "get_project_state": "Checking the production state",
        "list_phases": "Reading the phase plan",
        "get_ui_contract": "Reading the phase's interaction plan",
        "run_phase": "Running a pipeline phase",
        "write_analysis_interpretation": "Saving analysis interpretation",
        "write_brief": "Saving the brief",
        "write_production_design": "Saving production design",
        "write_treatment": "Saving the treatment",
        "write_storyboard_bundle": "Saving the storyboard",
        "write_bible": "Saving the Bible",
        "write_shotlist": "Saving the shot list",
        "approve_gate": "Requesting approval",
        "set_gate_state": "Updating the phase status",
        "rewind": "Rewinding the pipeline",
        "get_bible": "Reading the Bible",
        "run_sanity": "Running consistency checks",
        "estimate_cost": "Estimating cost",
        "show_artifact": "Preparing an artifact view",
        "next_render_shot": "Picking the next shot to render",
        "record_render": "Recording a render",
        "get_render_manifest": "Reading the render manifest",
        "save_frame_audit": "Auditing the frame",
        "get_frame_audit": "Reading the frame audit",
        "get_ledger": "Reading the intent ledger",
        "set_ledger_attribute": "Recording creative intent",
        "lock_ledger_attribute": "Locking creative intent",
        "remove_ledger_attribute": "Removing a ledger entry",
        "send_feedback": "Recording feedback",
        "copy_project_file": "Checking a project reference",
        "prepare_generation_batch": "Preparing a generation batch",
        "get_generation_batches": "Reading generation batches",
        // Claude Code runtime built-ins
        "ToolSearch": "Loading tools",
        "Task": "Delegating a subtask",
        "Bash": "Running a command",
        "Read": "Reading a file",
        "Write": "Writing a file",
        "Edit": "Editing a file",
        "Glob": "Finding files",
        "Grep": "Searching files",
        "WebSearch": "Searching the web",
        "WebFetch": "Fetching a page",
        "TodoWrite": "Planning steps",
    ]
}

private extension String {
    var capitalizedFirst: String {
        guard let first = first else { return self }
        return first.uppercased() + dropFirst()
    }
}
