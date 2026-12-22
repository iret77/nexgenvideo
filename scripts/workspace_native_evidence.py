"""Independent native case validation; no app execution or synthetic success records."""
from pathlib import Path
import json
import workspace_ui_acceptance as checks


LEGACY_CASES = {"workspace", "cards", "analysis", "provenance", "musicvideo", "hoststates", "storyboard"}


def validate_case(case, rows, output, scale):
    if case not in checks.ALL_CASES or scale not in checks.SCALES:
        return False, []
    completed = [row for row in rows if row.get("event") == "completed"]
    expected = 3 if case == "generationrecovery" else 1
    if (len(completed) != expected or any(row.get("scale") != scale for row in completed)
        or any(row.get("case", "workspace") != case for row in completed)
        or any(row.get("event") == "failed" for row in rows)):
        return False, []
    try:
        if case == "embeddedtools":
            from embedded_production_tools_evidence import validate
            event = [row for row in rows if row.get("event") == "embedded-production-tools"]
            if len(event) != 1 or event[0].get("evidenceDirectory") != "scale-150-embedded-tools":
                return False, []
            result = validate(output / "scale-150-embedded-tools", scale)
            if {key: value for key, value in event[0].items() if key not in {"event", "os", "evidenceDirectory"}} != result:
                return False, []
            valid, images = True, ["scale-150-embedded-tools/" + name for name in result["native"]["screenshots"]]
        elif case in LEGACY_CASES:
            valid, images = legacy_case(case, rows, output, scale)
        else:
            names = {
                "phasestates": "production_phase_states_evidence",
                "decisions": "production_decisions_evidence",
                "modelchoice": "model_choice_evidence",
                "filmflow": "filmflow_owner_evidence",
                "ledger": "ledger_owner_evidence", "captionrevision": "caption_revision_evidence",
                "exportformats": "export_formats_evidence", "exportrecovery": "export_recovery_evidence",
                "layeredtimeline": "layered_timeline_evidence", "aienhanced": "ai_enhanced_owner_evidence",
                "framecontinuation": "frame_continuation_owner_evidence", "nativeextension": "native_extension_owner_evidence",
                "timelineediting": "timeline_editing_evidence", "chronologynegative": "chronology_negative_evidence",
                "sanitynegative": "sanity_negative_evidence", "animatedstill": "animated_still_evidence",
                "frames": "frames_owner_evidence", "manualvideomodes": "manual_video_modes_evidence",
                "sourceoperations": "source_operations_evidence", "mediabrowser": "media_browser_owner_evidence",
                "appnle": "app_nle_owner_evidence", "filmreview": "filmreview_evidence",
                "corefilmreview": "corefilmreview_evidence", "planning": "planning_evidence",
                "genericnle": "generic_nle_evidence", "medialibrary": "media_library_evidence",
                "animationaudio": "animation_audio_evidence", "manualgeneration": "manual_generation_evidence",
                "performance": "performance_evidence", "performanceroles": "performance_role_evidence", "textcaptions": "text_captions_evidence",
                "generationrecovery": "generation_recovery_evidence",
            }
            valid, images = getattr(checks, names[case])(rows, output, scale)
        return valid and all(valid_image(output, name) for name in images), images
    except (KeyError, IndexError, TypeError, ValueError, OSError, AttributeError, OverflowError):
        return False, []


# Lane clicks the native analysis acceptance performs: (lane, zoom, target seconds) on a 12 s fixture with
# sections starting at 0 s and 6 s.
EXPECTED_ANALYSIS_LANE_SEEKS = [
    ("analysis.energy", 4, 1.5), ("analysis.grid", 4, 4.5), ("analysis.waveform", 4, 9), ("analysis.grid", 1, 3),
]


def analysis_lane_seeks_valid(seeks):
    """Every lane click moved the playhead to the clicked time and selected the section under it."""
    if not isinstance(seeks, list) or len(seeks) != len(EXPECTED_ANALYSIS_LANE_SEEKS):
        return False
    for seek, (lane, zoom, target) in zip(seeks, EXPECTED_ANALYSIS_LANE_SEEKS):
        if not isinstance(seek, dict) or (seek.get("lane"), seek.get("zoom"), seek.get("target")) != (lane, zoom, target):
            return False
        position, selected = seek.get("position"), seek.get("selectedStart")
        if type(position) not in (int, float) or abs(position - target) > 0.05:
            return False
        if selected != (0 if target < 6 else 6):
            return False
    return True


def card_coverage_complete(card):
    """Recomputes the paged card coverage from its slices instead of trusting the reported fraction."""
    slices = card.get("slices")
    if not isinstance(slices, list) or not slices:
        return False
    heights, intervals = [], []
    for item in slices:
        frame = item.get("frame") if isinstance(item, dict) else None
        interval = item.get("cardInterval") if isinstance(item, dict) else None
        if not isinstance(frame, dict) or not isinstance(interval, dict):
            return False
        height, start, end = frame.get("height"), interval.get("start"), interval.get("end")
        if any(type(value) not in (int, float) for value in (height, start, end)):
            return False
        if not 0 <= start < end:
            return False
        heights.append(height)
        intervals.append((start, end))
    # Swift pages within BorderWidth.thin of the first slice's card height and clamps intervals to it.
    if heights[0] <= 0 or any(abs(height - heights[0]) > 1 for height in heights):
        return False
    if any(end > heights[0] + 1e-6 for _, end in intervals):
        return False
    covered = 0.0
    for start, end in sorted(intervals):
        if start > covered + 1e-6:
            return False
        covered = max(covered, end)
    return abs(covered - heights[0]) < 1e-6 and (card.get("fitsBoard") is True or len(slices) >= 2)


def valid_image(root, name):
    if not isinstance(name, str) or not name or Path(name).is_absolute() or ".." in Path(name).parts:
        return False
    path = root / name
    return (path.resolve().is_relative_to(root.resolve()) and not path.is_symlink()
            and path.is_file() and path.stat().st_size > 1000
            and path.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"))


def history_evidence(row, output, scale):
    from production_project_structure import approved_tool_names, describe, describe_session
    from production_structure_fixture import SHAPE
    name = "production-activity-history"
    directory = name + "-" + str(round(scale * 100))
    root = output / directory
    if row.get("scale") != scale or row.get("viewport") != "960pt":
        return False, []
    session = json.loads((root / "synthetic-session.json").read_text())
    structure = describe_session(session, approved_tool_names())
    if (structure["resultSummaries"] != [
            {"kind": "projectInit", "factStates": {"ok": 2}},
            {"kind": "audioAnalysis", "factStates": {"ok": 2, "attention": 2, "info": 1}}]
            or structure["decisions"] != {"taskTitleOnly": 1, "taskWithDirection": 1, "withTypedText": 1,
                                          "legacyChoice": 1, "material": 1, "scopedChoice": 1}):
        return False, []
    directions = [message for message in session["messages"]
                  if (message.get("userPresentation") or {}).get("typedText") == "Seedance oder Minimax H3?"]
    if len(directions) != 1:
        return False, []
    sample = root / "structure-sample"
    if describe(sample) != json.loads(SHAPE.read_bytes()):
        return False, []
    stored = [json.loads(path.read_bytes()) for path in (sample / "chat").glob("*.json")]
    long_session = max(stored, key=lambda record: len(record["messages"]))
    short_session = min(stored, key=lambda record: len(record["messages"]))
    stored_words = [message["id"].upper() for message in long_session["messages"]
                    if (message.get("userPresentation") or {}).get("typedText") == "Seedance oder Minimax H3?"]
    if len(stored_words) != 1 or directions[0]["id"].upper() in stored_words:
        return False, []
    progress = json.loads((root / (name + ".json")).read_text())
    clicks = [item["id"] for item in progress["interactions"] if item.get("kind") == "pointer"]
    audio_ids = [message["id"].upper() for message in session["messages"] if message["role"] == "assistant"
                 and any(block.get("id") == "recorded-analysis" and block.get("name") == "show_result_summary"
                         and json.loads(block["input"])["title"] == "Audio analysis interpreted"
                         for block in message["blocks"])]
    replies = [item["evidence"] for item in progress["interactions"]
               if item.get("kind") == "verified-state" and item.get("label") == "reply during Treatment"]
    fields = [item["field"] for item in progress["interactions"]
              if item.get("kind") == "text" and item["field"].get("id") == "agent.composer.input"]
    draft = "Keep the camera direction."
    if (clicks[:1] != ["agent.composer.input"] or "agent.transcript.reply" in clicks
            or len(fields) != 1 or fields[0]["actual"] != draft or fields[0]["editorText"] != draft
            or len(replies) != 1 or audio_ids != [replies[0]["target"]]
            or replies[0]["title"] != "Reply to Audio analysis interpreted"
            or replies[0]["draft"] != draft or replies[0]["input"] != draft
            or replies[0].get("sendEnabled") is not False
            or replies[0]["reason"] != "Wait for the current task to finish before sending this reply."
            or not any(item.get("kind") == "visible-group"
                       and item["ids"] == ["agent.composer.input", "agent.composer.send", "agent.reply.blocker"]
                       for item in progress["interactions"])):
        return False, []
    short_clicks = ["agent.decision.words." + message["id"].upper() for message in short_session["messages"]
                    if (message.get("userPresentation") or {}).get("typedText")]
    if ("agent.decision.words." + directions[0]["id"].upper() not in clicks
            or "agent.decision.words." + stored_words[0] not in clicks
            or "agent.history.select." + short_session["id"].upper() not in clicks
            or not all(item in clicks for item in short_clicks)
            or clicks.count("treatment.finding.endingTurn.closing") != 2
            or "agent.diagnostics.copy" not in clicks or "agent.decisions.phase.brief" not in clicks):
        return False, []
    transcript = json.loads((root / "actual-transcript.json").read_text())
    results = [(block["toolUseId"], block["isError"]) for message in transcript for block in message["blocks"]
               if block["kind"] == "toolResult" and block["toolUseId"] in {"rejected-treatment", "retried-treatment"}]
    if results != [("rejected-treatment", True), ("retried-treatment", False)]:
        return False, []
    images = progress["screenshots"]
    if (progress.get("failure") is not None
            or not all(sum(image.endswith("-" + suffix + ".png") for image in images) == 1 for suffix in (
                "retained-reply-during-retry-960",
                "focused-diagnostics-960", "phase-decisions-960", "earlier-session-words",
                "stored-session-direction", "stored-session-diagnostics", "stored-earlier-session",
                "stored-treatment-v1-findings", "stored-treatment-v1-coda", "stored-treatment-v2-findings",
                "stored-treatment-v2-coda"))):
        return False, []
    return True, [directory + "/" + image for image in images]


def legacy_case(case, rows, output, scale):
    def events(name):
        return [row for row in rows if row.get("event") == name]
    def one(name):
        values = events(name)
        if len(values) != 1:
            raise ValueError("Expected one " + name)
        return values[0]
    def flags(row, names):
        return all(row.get(key) is True for key in names)
    def unchanged(row, *names):
        return all(checks.sha256_string(row.get(name + "SHA256Before"))
                   and row.get(name + "SHA256After") == row[name + "SHA256Before"] for name in names)
    images = []
    if case == "workspace":
        workspace = events("workspace"); hidden = one("panels-hidden"); narrow = one("narrow-production")
        library = one("media-library"); keyboard = one("text-keyboard-isolation"); invariant = one("invariants")
        inspector = events("inspector"); keyframes = [row for row in inspector if row.get("keyframes") == "open"]
        images = [row.get("screenshot") for row in workspace + [hidden, narrow, library]]
        images += [row.get("screenshot") for row in inspector if row.get("keyframes") != "open"]
        images += [layout.get("screenshot") for row in keyframes for layout in row.get("laneLayoutEvidence", [])]
        valid = ({row.get("workspace") for row in workspace} == checks.EXPECTED_WORKSPACES
            and len(workspace) == len(checks.EXPECTED_WORKSPACES)
            and set(narrow.get("workbenchControls", [])) == {"production.sidebar", "production.status"}
            and library.get("assetCount") == 500 and set(library.get("types", [])) == {"image", "audio", "document"}
            and flags(library, ("nestedFolderOpened", "workspaceStatePreserved"))
            and library.get("searchSelectedAsset") == "fixture-498"
            and flags(keyboard, ("spaceEditsText", "deleteEditsText", "selectAllTargetsText", "timelineUnchanged",
                "mediaUnchanged", "selectionUnchanged", "playbackUnchanged"))
            and {(row.get("family"), row.get("keyframes")) for row in inspector} == checks.EXPECTED_INSPECTOR_CASES
            and len(inspector) == len(checks.EXPECTED_INSPECTOR_CASES)
            and len(keyframes) == len(checks.EXPECTED_KEYFRAME_LANES)
            and all(checks.valid_keyframe_lane_evidence(row) for row in keyframes)
            and flags(invariant, ("liveStateUnchanged", "projectBytesUnchanged", "undoUnchanged", "workingCopyUnchanged"))
            and unchanged(invariant, "project", "workingCopy")
            and len(images) == 8 + len(checks.EXPECTED_INSPECTOR_CASES) + len(checks.EXPECTED_KEYFRAME_LANES))
    elif case == "cards":
        row = one("project-cards"); images = [row.get("screenshot")]
        valid = (abs(row.get("width", 0) - 213) <= 1 and abs(row.get("height", 0) - 170.4) <= 1
                 and row.get("opened") == ["Claude Mouse.ngv"] and len(row.get("unavailableFrames", [])) == 3
                 and flags(row, ("openVerified", "unavailableDisabled", "unavailableContentSeparated")))
    elif case == "analysis":
        row = one("analysis-interaction"); images = row.get("screenshots", [])
        extra_valid, extra_images = checks.analysis_remeasurement_evidence(rows, output, scale)
        widths = [row.get(key) for key in ("initialWidth", "zoomedWidth", "fittedWidth", "zoom4Width")]
        scrub = row.get("scrubPlayedPosition")
        valid = (row.get("selectedStart") == 6 and row.get("playedPosition", 0) > 6.1 and row.get("zoom") == 2
                 and all(type(width) in (int, float) for width in widths) and widths[0] > 0
                 and abs(widths[1] - 2 * widths[0]) <= 1 and abs(widths[2] - widths[0]) <= 1
                 and abs(widths[3] - 4 * widths[0]) <= 1 and analysis_lane_seeks_valid(row.get("laneSeeks"))
                 and type(scrub) in (int, float) and 9.05 < scrub < 11.5
                 and flags(row, ("fitRestored", "changedSourceDisabled", "savedProjectUnchanged"))
                 and unchanged(row, "project")
                 and len(images) == 3 and extra_valid)
        images = images + extra_images
    elif case == "provenance":
        row = one("asset-provenance"); images = row.get("screenshots", [])
        origins = row.get("expectedOrigins")
        valid = (row.get("families") == ["imported", "generated", "enhanced", "offline"]
                 and isinstance(origins, dict) and set(origins) == set(row["families"])
                 and all(isinstance(rows, dict) and rows for rows in origins.values())
                 and row.get("renderedOrigins") == origins
                 and unchanged(row, "project", "workingCopy")
                 and flags(row, ("syntheticReceipts", "exactOriginRendered", "originalSelected", "offlineActionsCorrect",
                     "projectUnchanged", "legacyNameReadable")) and row.get("viewportWidth") == 440
                 and row.get("viewportHeight") == 650 and len(images) == 7)
    elif case == "musicvideo":
        row = one("musicvideo-startup"); images = row.get("screenshots", [])
        viewed = row.get("viewedPhases")
        invariants = row.get("invariantChecks")
        valid = (row.get("phases") == checks.MUSICVIDEO_V2_PHASES and len(images) == 3
                 and isinstance(viewed, list) and [item.get("phase") for item in viewed] == checks.MUSICVIDEO_V2_PHASES[2:]
                 and all(item.get("selectedPhase") == item["phase"] and item.get("currentPhase") == "project_init"
                         and item.get("decision") == "Track" and item.get("workflowControlsAbsent") is True for item in viewed)
                 and isinstance(invariants, dict) and len(invariants) == 10 and all(value is True for value in invariants.values())
                 and flags(row, ("externalPackLoaded", "exactBinding", "libraryDidNotAssignTrack", "viewingDidNotAdvance",
                     "disabledApprovalDidNotMutate", "intakeCheckpointSettled", "artifactTabsExcludeWorkflowControls",
                     "pipelineRestored", "tasksReachable")))
    elif case == "hoststates":
        row = one("host-state-history"); images = list(row.get("screenshots", []))
        valid = (len(images) == 1 and flags(row, ("supersededRequestHasNoAction", "resetApprovalsMarked",
                 "revisionNamesResetApprovals", "rejectedFirstWriteNotUnverified")))
        if [row.get("event") for row in rows if row.get("event") in {
                "host-state-history", "agent-structured-owner", "agent-review-child-owner", "completed"}] != [
                "host-state-history", "agent-structured-owner", "agent-review-child-owner", "completed"]:
            return False, []
        structured = one("agent-structured-owner")
        directory = "scale-" + str(round(scale * 100)) + "-agent-structured"
        if structured.get("evidenceDirectory") != directory:
            return False, []
        from agent_structured_results_evidence import validate_owner
        verified = validate_owner(output / directory, scale)
        recorded = json.loads((output / directory / "agent-structured-result.json").read_text())
        if {key: value for key, value in structured.items() if key not in {"event", "os", "evidenceDirectory"}} != recorded:
            return False, []
        images += [directory + "/" + name for name in verified["images"]]
        children = one("agent-review-child-owner")
        if (type(children.get("scale")) not in (int, float)
                or any(type(backend.get("scale")) not in (int, float) for backend in children.get("backends", []))):
            return False, []
        directory = "scale-" + str(round(scale * 100)) + "-review-children"
        if children.get("evidenceDirectory") != directory:
            return False, []
        from review_child_owner_evidence import validate as validate_children
        verified = validate_children(output / directory, scale)
        if {key: value for key, value in children.items() if key not in {"event", "os", "evidenceDirectory"}} != verified:
            return False, []
        images += [directory + "/" + backend["backend"] + "/" + name
                   for backend in verified["backends"] for name in backend["native"]["screenshots"]]
    else:
        row = one("storyboard-review"); production = one("production-workbench"); utility = one("agent-activity")
        cards = production.get("storyboardCards", [])
        planned = production.get("plannedShotIDs")
        expected_cards = (list(zip(planned, checks.STORYBOARD_STEPS, checks.STORYBOARD_ACTIONS))
                          if isinstance(planned, list) and len(planned) == len(checks.STORYBOARD_STEPS) else [])
        cards_valid = (len(expected_cards) == 2 and isinstance(cards, list) and len(cards) == len(expected_cards)
            and all(isinstance(card, dict) and card.get("shotID") == shot and card.get("stepID") == step
                and card.get("subject") == subject
                and flags(card, ("cardBound", "headerVisible", "renderedDescription", "rawFieldsAbsent",
                                 "sketchThumbnailsShown", "framingRendered", "momentIntentRendered", "slicesHaveText"))
                and type(card.get("coveredFraction")) in (int, float) and abs(card["coveredFraction"] - 1) < 1e-6
                and card_coverage_complete(card)
                and isinstance(card.get("screenshot"), str)
                and isinstance(card.get("slices"), list) and len(card["slices"]) > 0
                and all(isinstance(item, dict) and isinstance(item.get("screenshot"), str) and item["screenshot"]
                        for item in card["slices"])
                for card, (shot, step, subject) in zip(cards, expected_cards))
            and len({card["screenshot"] for card in cards}) == len(expected_cards))
        slice_images = [item["screenshot"] for card in cards for item in card["slices"]] if cards_valid else []
        cards_valid = cards_valid and len(set(slice_images)) == len(slice_images)
        activity_valid, activity_images = checks.activity_evidence(rows, output, scale)
        history_valid, history_images = history_evidence(one("production-activity-history"), output, scale)
        approved = row.get("approvalSHA256")
        requested = row.get("requestedFingerprint")
        bytes_valid = (checks.sha256_string(approved) and row.get("requestedStoryboardSHA256") == approved
            and checks.sha256_string(requested) and row.get("shownFingerprint") == requested
            and row.get("pipelineShownFingerprint") == requested
            and checks.sha256_string(row.get("revisedStoryboardSHA256")) and row["revisedStoryboardSHA256"] != approved
            and checks.sha256_string(row.get("revisedFingerprint")) and row["revisedFingerprint"] != requested
            and row.get("changedShownFingerprint") == row["revisedFingerprint"]
            and unchanged(row, "gates", "project"))
        valid = (row.get("cardDestination") == "Storyboard" and row.get("pipelineDestination") == "Storyboard"
            and row.get("productionContract") == "core.production.v2" and bytes_valid
            and flags(row, ("openedTabWithoutModal", "tabRoundTrip", "pipelineActionSameTarget", "approvalControlsUsable",
                "approvalReadyForRequestedRevision", "shownBytesMatchApproval", "changeMarked", "declinedFromStoryboard",
                "gatesUnchanged", "savedProjectUnchanged"))
            and len(row.get("screenshots", [])) == 2 and checks.valid_production_workbench(production)
            and cards_valid and len(utility.get("screenshots", [])) == 3
            and activity_valid and history_valid)
        images = (row.get("screenshots", []) + production.get("screenshots", []) + utility.get("screenshots", [])
                  + [card.get("screenshot") for card in cards] + slice_images + activity_images + history_images)
    return valid, images
