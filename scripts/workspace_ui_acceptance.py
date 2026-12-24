"""Exercise and verify the native five-workspace editor on macrunner."""
import argparse
from collections import Counter
import hashlib
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import time
import uuid

from manual_generation_extended_evidence import domain_states, manual_generation_extended_evidence
from app_nle_owner_evidence import app_nle_owner_evidence
from media_browser_owner_evidence import media_browser_owner_evidence
from generation_recovery_acceptance import generation_recovery_evidence, run_generation_recovery
from export_owner_evidence import export_formats_evidence, export_recovery_evidence, film_delivery_evidence
from filmflow_owner_evidence import filmflow_owner_evidence
from export_recovery_acceptance import run_export_recovery


EXPECTED_WORKSPACES = {"media", "production", "edit", "postproduction", "export"}
EXPECTED_INSPECTOR_CASES = {
    ("text", None),
    ("video", "closed"),
    ("video", "open"),
    ("effects", None),
    ("ai", None),
    ("audio", "closed"),
    ("audio", "open"),
    ("mixed", None),
    ("asset", None),
    ("caption", None),
}
EXPECTED_KEYFRAME_LANES = {
    "audio": ["volume"],
    "video": ["position", "scale", "rotation", "opacity", "crop"],
}
SCALES = (1.0, 1.25, 1.5)
from source_operations_evidence import source_operations_evidence
from timeline_editing_evidence import timeline_editing_evidence
from layered_timeline_evidence import layered_timeline_evidence
from manual_video_modes_evidence import manual_video_modes_evidence
from color_reference_evidence import validate as validate_color_reference
from postproduction_rendered_evidence import validate as rendered_postproduction_evidence

from model_choice_evidence import model_choice_evidence
from workspace_ui_sections import SECTIONS, image_gate_sections

# The entry ids the image gate requires: the sections of migrated cases and the whole-case id of the others.
IMAGE_GATE_SECTIONS = image_gate_sections()

ALL_CASES = ("embeddedtools", "phasestates", "decisions", "modelchoice", "filmflow", "ledger", "captionrevision", "exportformats", "exportrecovery", "workspace", "cards", "analysis", "provenance", "musicvideo", "hoststates", "storyboard", "filmreview", "planning", "genericnle", "corefilmreview", "medialibrary", "animationaudio", "manualgeneration", "performance", "performanceroles", "textcaptions", "generationrecovery", "appnle", "mediabrowser", "sourceoperations", "manualvideomodes", "frames", "chronologynegative", "sanitynegative", "animatedstill", "aienhanced", "framecontinuation", "nativeextension", "timelineediting", "layeredtimeline")
# Long cases run at 150 and 100 %; 125 % never caught a defect of its own there.
LONG_CASES = frozenset({"filmreview", "hoststates", "corefilmreview", "performance", "frames", "performanceroles"})


def case_scales(case):
    if case == "embeddedtools":
        return (1.5,)
    return (1.0, 1.5) if case in LONG_CASES else SCALES


ACCEPTANCE_SCOPES = {"embeddedtools": ("embeddedtools",), "phasestates": ("phasestates",), "decisions": ("decisions",), "modelchoice": ("modelchoice",), "filmflow": ("filmflow",), "ledger": ("ledger",), "captionrevision": ("captionrevision",), "exportformats": ("exportformats",), "exportrecovery": ("exportrecovery",), "layeredtimeline": ("layeredtimeline",), "aienhanced": ("aienhanced",), "framecontinuation": ("framecontinuation",), "nativeextension": ("nativeextension",), "all": ALL_CASES, "timelineediting": ("timelineediting",), "chronologynegative": ("chronologynegative",), "sanitynegative": ("sanitynegative",), "animatedstill": ("animatedstill",), "frames": ("frames",), "filmreview": ("filmreview",), "activity": ("storyboard",), "planning": ("planning",), "genericnle": ("genericnle",), "corefilmreview": ("corefilmreview",), "medialibrary": ("medialibrary",), "animationaudio": ("animationaudio",), "manualgeneration": ("manualgeneration",), "performance": ("performance",), "performanceroles": ("performanceroles",), "textcaptions": ("textcaptions",), "generationrecovery": ("generationrecovery",), "appnle": ("appnle",), "mediabrowser": ("mediabrowser",), "sourceoperations": ("sourceoperations",), "manualvideomodes": ("manualvideomodes",)}
MUSICVIDEO_PHASES = ["project_init", "analysis", "brief", "production_design", "treatment",
                    "storyboard", "bible", "shotlist", "sanity", "frames", "render"]
MUSICVIDEO_ARTIFACTS = ["Project", "Analysis", "Project Brief", "Production Design", "Treatment",
                       "Storyboard", "References", "Shot List", "Review", "Review", "Review"]


def sha256_string(value):
    return isinstance(value, str) and len(value) == 64 and all(char in "0123456789abcdef" for char in value)


def owner_planning_evidence(row, generated):
    """True only when the owner film's native planning, reopen and (for generated shots) generation records prove each step."""
    def ints(*values):
        return all(type(value) is int for value in values)
    try:
        states = {}
        for item in row["nativeEvidence"]["interactions"]:
            if item.get("kind") == "verified-state":
                states.setdefault(item.get("label"), []).append(item.get("evidence"))
        reopened, canonical = row.get("reopened"), row.get("canonicalSHA256")
        if (not isinstance(canonical, dict) or not canonical or not isinstance(reopened, dict)
            or reopened.get("canonicalSHA256") != canonical or reopened.get("approvedPhases") != row.get("phases")
            or reopened.get("complete") is not True):
            return False
        single = {}
        for label in ("native Script revision", "multiple moments with native Undo and Redo", "two moments within one shot",
                      "native Shot Planning Undo and Redo", "native pre-render inspection"):
            if len(states.get(label, [])) != 1:
                return False
            single[label] = states[label][0]
        script, moments = single["native Script revision"], single["multiple moments with native Undo and Redo"]
        animatic, shot = single["two moments within one shot"], single["native Shot Planning Undo and Redo"]
        moment_ids = moments.get("momentIDs")
        if (not ints(script.get("before"), script.get("after")) or script["after"] <= script["before"]
            or not isinstance(script.get("title"), str) or not script["title"]
            or not isinstance(moment_ids, list) or len(moment_ids) < 2 or len(set(moment_ids)) != len(moment_ids)
            or not ints(moments.get("addedRevision"), moments.get("undoneRevision"), moments.get("redoneRevision"))
            or not moments["addedRevision"] < moments["undoneRevision"] < moments["redoneRevision"]
            or not all(animatic.get(key) is True for key in ("playingWhenLeaving", "stoppedAfterLeaving", "playbackDetached"))
            or not isinstance(animatic.get("boardFingerprintBefore"), str) or not animatic["boardFingerprintBefore"]
            or animatic.get("boardFingerprintAfter") != animatic["boardFingerprintBefore"]
            or not sha256_string(animatic.get("timelineSHA256Before")) or animatic.get("timelineSHA256After") != animatic["timelineSHA256Before"]
            or not sha256_string(animatic.get("firstImageSHA256")) or not sha256_string(animatic.get("secondImageSHA256"))
            or animatic["firstImageSHA256"] == animatic["secondImageSHA256"]
            or not ints(shot.get("before"), shot.get("applied"), shot.get("undone"), shot.get("redone"))
            or not shot["before"] < shot["applied"] < shot["undone"] < shot["redone"]
            or not all(sha256_string(single["native pre-render inspection"].get(key)) for key in ("fingerprint", "reviewEvidenceSHA256"))):
            return False
        sketches, ranges = states.get("native sketch assignment", []), states.get("native source range", [])
        automatic = states.get("automatic Storyboard sketch through actual tools", []) if generated else []
        assigned = [sketch.get("momentID") for sketch in sketches + automatic]
        if (not sketches or len(set(assigned)) != len(assigned) or not set(moment_ids) <= set(assigned)
            or not all(sha256_string(sketch.get("imageSHA256")) and sha256_string(sketch.get("sourceSHA256")) for sketch in sketches)
            or not ranges or len({item.get("shotID") for item in ranges}) != len(ranges)
            or not all(isinstance(item.get("shotID"), str) and sha256_string(item.get("sha256")) and item.get("startTicks") == 0
                       and type(item.get("durationTicks")) is int and item["durationTicks"] > 0 for item in ranges)):
            return False
        if generated:
            references = states.get("native shot reference", [])
            generations = states.get("real HTTP generation approved natively", [])
            if (not references or not all(isinstance(item.get("shotID"), str) and isinstance(item.get("assetID"), str)
                                          and sha256_string(item.get("sha256")) for item in references)
                or not generations or not all(isinstance(item.get("takeID"), str) and item["takeID"]
                    and all(sha256_string(item.get(key)) for key in ("outputSHA256", "promptSHA256"))
                    and type(item.get("providerRequests")) is int and item["providerRequests"] > 0 for item in generations)
                or len(states.get("native whole-take selection", [])) < 1
                or len(states.get("native reviewed range selected and inserted", [])) < 1):
                return False
        return True
    except (KeyError, TypeError, AttributeError):
        return False


def valid_review_binding(row):
    return (row.get("approvalState") == "approved" and sha256_string(row.get("approvalSHA256"))
            and row.get("openedFromPhase") == ("brief" if row["phase"] == "project_init" else "project_init")
            and (row.get("phase") == "project_init" or (
                row.get("artifactSHA256") == row["approvalSHA256"] and sha256_string(row.get("lineageSHA256")))))


def valid_native_gate_evidence(rows):
    if (not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows)
        or [row.get("phase") for row in rows] != MUSICVIDEO_PHASES):
        return False
    for index, row in enumerate(rows):
        next_phase = MUSICVIDEO_PHASES[index + 1] if index + 1 < len(MUSICVIDEO_PHASES) else "complete"
        if (row.get("nextPhase") != next_phase or row.get("handoffPhase") != next_phase
            or row.get("openedFromPhase") not in MUSICVIDEO_PHASES or row.get("openedFromPhase") == row["phase"]
            or row.get("selectedPhaseAfter") != ("render" if next_phase == "complete" else next_phase)
            or row.get("controlID") != "agent.gate.approve" or row.get("openControlID") != "agent.gate.show-phase" or not valid_review_binding(row)
            or row.get("surface") != "production"
            or row.get("artifactTitle") != MUSICVIDEO_ARTIFACTS[index]
            or not isinstance(row.get("blockedReason"), str) or not row["blockedReason"].strip()
            or row.get("packagedInstructions") is not (next_phase != "complete")
            or (row.get("handoffInstructionsSHA256") is not None if next_phase == "complete"
                else not sha256_string(row.get("handoffInstructionsSHA256")))
            or not all(row.get(key) is True for key in (
                "blockedBeforeApproval", "readyBeforeClick", "approvedPersisted", "handoffHidden"))
            or not all(sha256_string(row.get(key)) for key in ("artifactSHA256", "gatesBeforeSHA256", "gatesAfterSHA256"))
            or row["gatesBeforeSHA256"] == row["gatesAfterSHA256"]
            or not isinstance(row.get("screenshots"), list) or len(row["screenshots"]) != 3
            or not all(isinstance(name, str) and name and Path(name).name == name for name in row["screenshots"])):
            return False
        try:
            uuid.UUID(row.get("handoffTurnID", ""))
        except (ValueError, TypeError, AttributeError):
            return False
    images = [name for row in rows for name in row["screenshots"]]
    return len(images) == len(set(images)) and len({row["handoffTurnID"] for row in rows}) == len(rows)


def valid_bible_blocker(row):
    if not isinstance(row, dict):
        return False
    reason = row.get("reason")
    return (
        row.get("phase") == "bible" and row.get("status") == "Incomplete" and row.get("futureStatus") == "Upcoming"
        and isinstance(reason, str) and "References" in reason and "reference images" in reason
        and not any(term in reason for term in ("bible.yaml", "/", "write_bible", "schema", "Not started"))
        and row.get("diagnosticOpenedByControl") == "pipeline.overview.dock.diagnostics"
        and all(row.get(key) is True for key in ("approvalUnavailable", "diagnosticMatchesReadiness",
                                               "diagnosticHiddenByDefault", "gatesUnchanged", "invalidArtifactPresent", "incompleteArtifactReadable"))
        and row.get("missingReference") == "bible/not-created-reference.png"
        and sha256_string(row.get("diagnosticSHA256"))
        and isinstance(row.get("screenshots"), list) and len(row["screenshots"]) == 2
    )


STORYBOARD_ACTIONS = ["A red circle crosses a pale wall.", "A blue square fills the blank frame."]
STORYBOARD_STEPS = ["step-event-red", "step-event-blue"]


def valid_production_workbench(row):
    if not isinstance(row, dict) or not all(row.get(key) is True for key in (
        "threeColumns", "noTimelineOrEmptyPreview", "shotInspectorBound", "twoStoryboardShots", "statusVisible",
    )) or len(row.get("screenshots", [])) != 3:
        return False
    if row.get("productionContract") != "core.production.v2" or row.get("workflowPhases") != CORE_V2_PHASES:
        return False
    screens = row.get("productionScreens")
    if (not isinstance(screens, list) or len(screens) != 3 or not all(isinstance(item, dict) for item in screens)
        or [item.get("phase") for item in screens] != ["project_init", "brief", "storyboard"]
        or [item.get("screenshot") for item in screens] != row["screenshots"]
        or not all(item.get("enrollmentOffered") is False and item.get("workflowSidebarShown") is True for item in screens)):
        return False
    planned = row.get("plannedShotIDs")
    if (not isinstance(planned, list) or len(planned) != 2 or len(set(planned)) != 2
        or not all(isinstance(shot, str) and shot.startswith("shot-") for shot in planned)):
        return False
    expected = [[("Starts at", start), ("Duration", "0:04"), ("Shot scale", "Wide"), ("Camera view", "Frontal"),
                 ("Composition", "Shape centered against an uncluttered pale background."), ("Moment 1 \u00b7 0:00", action)]
                for start, action in zip(("0:00", "0:04"), STORYBOARD_ACTIONS)]
    selections = row.get("shotInspectorSelections")
    return isinstance(selections, list) and len(selections) == len(expected) and all(
        isinstance(item, dict) and item.get("shotID") == shot and item.get("inspectorShotID") == shot
        and item.get("controlID") == f"storyboard.shot.{shot}"
        and item.get("renderedFields") == [{"label": label, "value": value} for label, value in fields]
        and item.get("rawFieldsAbsent") is True and item.get("previousSelectionAbsent") is True
        and sha256_string(item.get("sketchSHA256")) and item.get("shownSketchSHA256") == item["sketchSHA256"]
        for item, shot, fields in zip(selections, planned, expected)
    ) and len({item["sketchSHA256"] for item in selections}) == len(expected)


def native_film_screenshots(row):
    gates = row.get("nativeGateApprovals", [])
    bible = row.get("nativeBibleBlocker", {})
    generation = row.get("generation", {})
    return ([name for gate in (gates if isinstance(gates, list) else [])
             if isinstance(gate, dict) for name in gate.get("screenshots", [])]
            + (bible.get("screenshots", []) if isinstance(bible, dict) else [])
            + (generation.get("nativeScreenshots", []) if isinstance(generation, dict) else []))


def generation_timing(evidence):
    cut = evidence.get("plannedCutSeconds")
    duration = evidence.get("requestedDurationSeconds")
    provider_frames = evidence.get("providerDurationFrames")
    if (type(cut) not in (int, float) or not math.isfinite(cut) or abs(cut - 2.0) > 0.075
        or type(duration) is not int or duration != math.ceil(cut + 2)
        or type(provider_frames) is not int or provider_frames != duration * 30):
        return None
    cut_frames = math.floor(cut * 30 + 0.5)
    if (any(type(evidence.get(key)) is not int for key in (
            "generatedSourceStartFrame", "generatedSourceEndFrame", "importedSourceEndFrame", "totalFrames"))
        or evidence.get("generatedSourceStartFrame") != 30
        or evidence.get("generatedSourceEndFrame") != 30 + cut_frames
        or evidence.get("importedSourceEndFrame") != 129 - cut_frames
        or provider_frames < cut_frames + 60
        or evidence.get("totalFrames") != 129):
        return None
    return cut_frames, duration


def valid_native_generation(evidence):
    timing = generation_timing(evidence)
    if timing is None:
        return False
    cut_frames, duration = timing
    review_end = (cut_frames + 30) / 30
    approval, take = evidence.get("nativeApproval"), evidence.get("nativeTakeReview")
    interactions, screenshots = evidence.get("nativeInteractions"), evidence.get("nativeScreenshots")
    if (not isinstance(evidence.get("takeID"), str) or not evidence["takeID"].strip()
        or not isinstance(approval, dict) or not isinstance(take, dict) or not isinstance(interactions, list)
        or approval.get("authorityBefore") is not False
        or approval.get("continuationPhases") != ["render"] or approval.get("continuationHidden") is not True
        or any(type(approval.get(key)) is not int or approval[key] != 0
               for key in ("journalCountBefore", "requestCountBefore", "spendCountBefore"))
        or not isinstance(approval.get("authorityAfterID"), str) or not approval["authorityAfterID"].strip()
        or not sha256_string(approval.get("approvedPackageSHA256"))
        or approval["approvedPackageSHA256"] != evidence.get("packageID")
        or not isinstance(approval.get("pricingOverrideItemIDs"), list) or len(approval["pricingOverrideItemIDs"]) != 1
        or not all(isinstance(item, str) and item for item in approval["pricingOverrideItemIDs"])
        or take.get("takeIDBefore") != "" or take.get("takeIDAfter") != evidence.get("takeID")
        or type(take.get("findingsBefore")) is not int or take["findingsBefore"] != 0
        or take.get("selectedTakeIDBefore") is not None or take.get("selectedTakeIDAfter") != evidence.get("takeID")
        or not sha256_string(take.get("reviewSHA256"))
        or not isinstance(screenshots, list) or len(screenshots) != 4
        or not all(isinstance(name, str) and name and Path(name).name == name for name in screenshots)
        or len(set(screenshots)) != 4):
        return False
    findings = take.get("findings")
    passes = ["identity", "continuity", "timing", "camera", "audio", "style"]
    if (not isinstance(findings, list) or not all(isinstance(item, dict) for item in findings)
        or [item.get("pass") for item in findings] != passes):
        return False
    expected = [("generation-batch.approve", "unapproved", approval["authorityAfterID"]),
                ("take.open", "closed", "open"), ("take.picker", "", evidence["takeID"])]
    for index, finding in enumerate(findings):
        verdict = "conforms" if index == 0 else "acceptedDeviation"
        observation = finding.get("observation")
        if (finding.get("verdict") != verdict or finding.get("startSeconds") != 1 or finding.get("endSeconds") != review_end
            or not isinstance(observation, str) or not observation.startswith(f"Supplied acceptance decision: {passes[index]} ")):
            return False
        if index == 0:
            expected += [("take.verdict", "conforms", "rejected"), ("take.verdict", "rejected", "conforms")]
        else:
            expected.append(("take.verdict", "conforms", "acceptedDeviation"))
        expected += [("take.observation", "", observation), ("take.start", "0.0", "1.0"),
                     ("take.end", str(float(duration)), str(review_end)), ("take.record-pass", str(index), str(index + 1))]
    expected += [("take.save", "0", "6"), ("take.use", "none", evidence["takeID"]), ("take.close", "open", "closed")]
    expected.append(("take.workspace.select." + evidence["takeID"], "none", evidence["takeID"]))
    if len(interactions) != len(expected) or not all(isinstance(item, dict) for item in interactions):
        return False
    document_window = interactions[0].get("documentWindowNumber")
    sheet_window = interactions[2].get("windowNumber")
    if any(type(number) is not int or number <= 0 for number in (document_window, sheet_window)) or document_window == sheet_window:
        return False
    for index, (item, (control, before, after)) in enumerate(zip(interactions, expected)):
        before_matches = item.get("before") == before
        if control == "take.end":
            try:
                original_end = float(item.get("before"))
            except (TypeError, ValueError):
                return False
            before_matches = (isinstance(item.get("before"), str) and math.isfinite(original_end)
                              and abs(original_end - duration) < 1.0 / 30)
        if (item.get("index") != index or item.get("controlID") != control
            or not before_matches or item.get("after") != after
            or item.get("documentWindowNumber") != document_window
            or item.get("windowNumber") != (document_window if index < 2 or control.startswith("take.workspace.select.") else sheet_window)):
            return False
        frames = [item.get("frame"), item.get("viewport")]
        if not all(isinstance(frame, list) and len(frame) == 4
                   and all(type(value) in (int, float) and math.isfinite(value) for value in frame)
                   and frame[2] > 0 and frame[3] > 0 for frame in frames):
            return False
        frame, viewport = [dict(zip(("x", "y", "width", "height"), values)) for values in frames]
        if not contains_frame(viewport, frame):
            return False
    return True


def valid_frame(frame):
    return (
        isinstance(frame, dict)
        and set(frame) == {"height", "width", "x", "y"}
        and frame["height"] > 0
        and frame["width"] > 0
    )


def contains_frame(outer, inner, tolerance=1):
    return (
        inner["x"] >= outer["x"] - tolerance
        and inner["y"] >= outer["y"] - tolerance
        and inner["x"] + inner["width"]
        <= outer["x"] + outer["width"] + tolerance
        and inner["y"] + inner["height"]
        <= outer["y"] + outer["height"] + tolerance
    )


def matching_frame(first, second, tolerance=1):
    return all(abs(first[key] - second[key]) <= tolerance for key in first)


def valid_keyframe_layout(layout, expected_mode, expected_lanes):
    inspector = layout.get("inspectorFrame")
    panel = layout.get("panelFrame")
    ruler = layout.get("rulerFrame")
    ruler_overlay = layout.get("rulerOverlayFrame")
    lanes = layout.get("laneEvidence")
    if (
        layout.get("mode") != expected_mode
        or layout.get("reachableLaneLabels") != expected_lanes
        or not isinstance(layout.get("screenshot"), str)
        or not all(valid_frame(frame) for frame in [inspector, panel, ruler, ruler_overlay])
        or not contains_frame(inspector, ruler)
        or not matching_frame(ruler, ruler_overlay)
        or not isinstance(lanes, list)
        or any(not isinstance(item, dict) for item in lanes)
        or [item.get("property") for item in lanes] != expected_lanes
    ):
        return False
    if expected_mode == "stacked":
        target = layout.get("inspectorWidthTarget")
        if not isinstance(target, (int, float)) or abs(inspector["width"] - target) > 1:
            return False
    elif "inspectorWidthTarget" in layout:
        return False
    for lane in lanes:
        clip = lane.get("clipFrame")
        label = lane.get("labelFrame")
        track = lane.get("trackFrame")
        overlay = lane.get("overlayFrame")
        if (
            lane.get("visible") is not True
            or not all(valid_frame(frame) for frame in [clip, label, track, overlay])
            or not contains_frame(clip, label)
            or not contains_frame(clip, track)
            or not contains_frame(inspector, label)
            or not contains_frame(inspector, track)
            or not matching_frame(track, overlay)
            or abs(track["x"] - ruler["x"]) > 1
            or abs(track["width"] - ruler["width"]) > 1
        ):
            return False
        if expected_mode == "side":
            if label["x"] + label["width"] > track["x"] + 1:
                return False
        elif label["y"] + label["height"] > track["y"] + 1:
            return False
    return True


def valid_keyframe_lane_evidence(row):
    expected = EXPECTED_KEYFRAME_LANES.get(row.get("family"))
    evidence = row.get("laneLayoutEvidence")
    if (
        expected is None
        or not isinstance(evidence, list)
        or any(not isinstance(item, dict) for item in evidence)
        or [item.get("mode") for item in evidence] != ["side", "stacked"]
    ):
        return False
    return all(
        valid_keyframe_layout(layout, mode, expected)
        for layout, mode in zip(evidence, ["side", "stacked"])
    )




def valid_generation_evidence(evidence):
    if not isinstance(evidence, dict):
        return False
    if not valid_native_generation(evidence):
        return False
    if (
        evidence.get("generatedShotIDs") != ["s001"]
        or evidence.get("importedShotIDs") != ["s002"]
        or evidence.get("spendEvents") != ["reserved", "submitted", "settled"]
        or evidence.get("requestMethods") != ["POST", "PUT", "POST", "GET", "GET", "GET"]
        or evidence.get("unexpectedRequestCount") != 0
        or any(type(evidence.get(key)) is not int or evidence[key] != 1 for key in (
            "submitCount", "pollCount", "resultCount", "downloadCount", "uploadCount",
        ))
    ):
        return False
    description = evidence.get("providerEvidence")
    if not isinstance(description, str) or not all(term in description for term in (
        "FalClient", "simulator", "no live provider",
    )):
        return False
    for key in ("compiledPromptSHA256", "referenceSHA256", "outputSHA256", "selectedSourceSHA256"):
        value = evidence.get(key)
        if not isinstance(value, str) or len(value) != 64 or any(char not in "0123456789abcdef" for char in value):
            return False
    return (
        evidence["selectedSourceSHA256"] == evidence["outputSHA256"]
        and all(isinstance(evidence.get(key), str) and evidence[key].strip() for key in (
            "batchID", "packageID", "takeID", "generationAssetID",
        ))
    )

def valid_musicvideo_review(row, output):
    if not isinstance(row, dict):
        return False
    viewport = row.get("viewport")
    controls = row.get("controls")
    if (
        row.get("route") != "mixed-musicvideo"
        or not valid_generation_evidence(row.get("generation"))
        or not valid_native_gate_evidence(row.get("nativeGateApprovals"))
        or not valid_bible_blocker(row.get("nativeBibleBlocker"))
        or not all(row.get(key) is True for key in (
            "nativeSequenceReview", "nativeStyleReview", "recordDisabledUntilReviewed",
            "reviewInputsPersisted", "timelineUnchangedByReview", "nativeExportSubmitted",
            "exportCompleted", "sequenceReviewBound", "styleReviewBound", "fullSongDuration", "reviewReelHasAudio",
        ))
        or not valid_frame(viewport)
        or viewport["width"] != 960 or viewport["height"] != 640
        or row.get("expectedDurationFrames") != 129
        or row.get("shotIDs") != ["s001", "s002"]
        or row.get("verifiedShotImages") != 2
        or row.get("verifiedMovingShots") != len(row["shotIDs"])
        or type(row.get("verifiedFrames")) is not int
        or row["verifiedFrames"] < 2 * len(row["shotIDs"])
        or row.get("sequenceFindingCount") != 1
        or not isinstance(row.get("styleFindingCount"), int) or row["styleFindingCount"] < 1
        or not isinstance(controls, list) or not controls
        or len(row.get("screenshots", [])) != 7
    ):
        return False
    for key, minimum in (("playbackSeconds", 4.26), ("decodedAudioSamples", 200000), ("decodedAudioRMS", 0.001),
                         ("decodedAudioCorrelation", 0.98)):
        value = row.get(key)
        if type(value) not in (int, float) or not math.isfinite(value) or value < minimum:
            return False
    if row["decodedAudioCorrelation"] > 1.000001:
        return False
    for item in controls:
        if not isinstance(item, dict):
            return False
        control, clip = item.get("control"), item.get("viewport")
        if (
            not valid_frame(control) or not valid_frame(clip)
            or not all(isinstance(value, (int, float)) and math.isfinite(value)
                       for frame in (control, clip) for value in frame.values())
            or not contains_frame(clip, control) or not contains_frame(viewport, clip)
        ):
            return False
    identifiers = {item.get("id") for item in controls}
    if not {
        "pipeline.overview.select.render", "sequence.disclosure", "sequence.build", "sequence.play",
        "sequence.shots", "sequence.start", "sequence.end", "sequence.evidence", "sequence.severity",
        "sequence.action", "sequence.add", "sequence.adjacent", "sequence.whole", "sequence.record",
        "style.disclosure", "style.begin", "style.record", "production.export",
    }.issubset(identifiers):
        return False
    if not any(isinstance(key, str) and key.startswith("style.choice.") for key in identifiers):
        return False
    if not any(isinstance(key, str) and key.startswith("style.observation.") for key in identifiers):
        return False
    transitions = row.get("pickerTransitions")
    if not isinstance(transitions, list) or not all(
        isinstance(item, dict) and all(isinstance(item.get(key), str) and item[key]
                                      for key in ("id", "before", "after"))
        and item["before"] != item["after"] for item in transitions
    ):
        return False
    expected_transitions = [
        {"id": "sequence.severity", "before": "warning", "after": "info"},
        {"id": "sequence.action", "before": "local_repair", "after": "accept"},
    ]
    style_choices = {key for key in identifiers if isinstance(key, str) and key.startswith("style.choice.")}
    if (transitions[:2] != expected_transitions or len(transitions) != 2 + len(style_choices)
        or len(style_choices) != row["styleFindingCount"]
        or {item["id"] for item in transitions[2:]} != style_choices
        or not all(item["before"] == "unreviewed" and item["after"] == "accepted_deviation"
                   for item in transitions[2:])
        or row.get("recordedSequenceSelection") != {"severity": "info", "action": "accept"}):
        return False
    try:
        names = [row[key] for key in ("movie", "deliveryReceipt")]
        if not all(isinstance(name, str) and name and Path(name).name == name for name in names):
            return False
        movie = (output / names[0]).read_bytes()
        receipt = json.loads((output / names[1]).read_text())
        return (
            len(movie) > 1000 and movie[4:8] == b"ftyp"
            and hashlib.sha256(movie).hexdigest() == row.get("outputSHA256") == receipt.get("output_sha256")
            and receipt.get("schema") == "delivery-attempt/v1"
            and receipt.get("status") == "succeeded"
            and receipt.get("output_byte_count") == len(movie)
            and receipt.get("probe_qc", {}).get("passed") is True
            and isinstance(receipt.get("sequence_review_sha256"), str)
            and len(receipt["sequence_review_sha256"]) == 64
        )
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        return False

POSTPRODUCTION_CONTROL_IDS = frozenset((
    "Position X", "Position Y", "Scale", "Rotation", "Opacity", "Speed",
    "flip arrow.left.and.right", "flip arrow.up.and.down",
    "color.exposure.ev", "color.contrast.amount", "color.highlightsShadows.highlights", "color.highlightsShadows.shadows",
    "color.blacksWhites.blacks", "color.blacksWhites.whites", "color.temperature.temperature", "color.temperature.tint",
    "color.vibrance.amount", "color.saturation.amount", "blur.sharpen.amount", "blur.noiseReduction.amount",
    "blur.noiseReduction.chroma", "blur.noiseReduction.detail", "detail.clarity.clarity", "detail.clarity.dehaze",
    "blur.gaussian.radius", "blur.motion.radius", "blur.motion.angle", "stylize.vignette.amount",
    "stylize.vignette.midpoint", "stylize.vignette.roundness", "stylize.vignette.feather", "stylize.grain.amount",
    "stylize.grain.size", "stylize.glow.intensity", "stylize.glow.radius", "stylize.glow.threshold", "stylize.glow.warmth",
    "key.chroma.keyHue", "key.chroma.tolerance", "key.chroma.softness", "key.chroma.spill",
    "Basic Correction bypass/reset and rendered exposure", "Lift color and rendered composition", "Lift level",
    "Gamma color and rendered composition", "Gamma level", "Gain color and rendered composition", "Gain level",
    "Curves Y", "Curves R", "Curves G", "Curves B", "Hue Curves Hue", "Hue Curves Sat", "Hue Curves Luma",
))


def postproduction_control_evidence(value):
    return (isinstance(value, dict) and isinstance(value.get("controls"), list)
            and all(isinstance(item, str) for item in value["controls"])
            and set(value["controls"]) == POSTPRODUCTION_CONTROL_IDS
            and len(value["controls"]) == len(POSTPRODUCTION_CONTROL_IDS)
            and value.get("playerItemCompositionExposureAndWheels") is True
            and value.get("baselineRestored") is True)


POSTPRODUCTION_NATIVE_VALUES = {
    "inspector.value.Position X": ("32",), "inspector.value.Position Y": ("18",),
    "inspector.value.Scale": ("80",), "inspector.value.Rotation": ("15",),
    "inspector.value.Opacity": ("75", "50"), "inspector.value.Speed": ("2.00",),
    **{"inspector.adjust.value." + key: values for key, values in {
        "color.exposure.ev": ("0.50", "1.00"), "color.contrast.amount": ("1.20",),
        "color.highlightsShadows.highlights": ("-0.30",), "color.highlightsShadows.shadows": ("0.30",),
        "color.blacksWhites.blacks": ("0.20",), "color.blacksWhites.whites": ("-0.20",),
        "color.temperature.temperature": ("7500",), "color.temperature.tint": ("20",),
        "color.vibrance.amount": ("0.30",), "color.saturation.amount": ("0.70",),
        "blur.sharpen.amount": ("0.80",), "blur.noiseReduction.amount": ("0.40",),
        "blur.noiseReduction.chroma": ("0.40",), "blur.noiseReduction.detail": ("0.30",),
        "detail.clarity.clarity": ("0.20",), "detail.clarity.dehaze": ("0.20",),
        "blur.gaussian.radius": ("10",), "blur.motion.radius": ("10",), "blur.motion.angle": ("30",),
        "stylize.vignette.amount": ("0.30",), "stylize.vignette.midpoint": ("0.30",),
        "stylize.vignette.roundness": ("0.20",), "stylize.vignette.feather": ("0.30",),
        "stylize.grain.amount": ("0.20",), "stylize.grain.size": ("2.00",),
        "stylize.glow.intensity": ("0.30",), "stylize.glow.radius": ("30",),
        "stylize.glow.threshold": ("0.40",), "stylize.glow.warmth": ("0.20",),
        "key.chroma.keyHue": ("0.20",), "key.chroma.tolerance": ("0.30",),
        "key.chroma.softness": ("0.30",), "key.chroma.spill": ("0.30",),
    }.items()},
}
POSTPRODUCTION_CAPTURE_LABELS = (
    "transform", "basic-correction", "detail", "blur", "motion-blur", "vignette", "film-grain", "glow", "chroma-key",
    "wheel-lift", "wheel-gamma", "wheel-gain", "curve-Y", "curve-R", "curve-G", "curve-B",
    "hue-curve-Hue", "hue-curve-Sat", "hue-curve-Luma",
)


def postproduction_native_evidence(interactions, screenshots):
    if (not isinstance(interactions, list) or not all(isinstance(item, dict) for item in interactions)
        or not isinstance(screenshots, list) or not all(isinstance(item, str) for item in screenshots)):
        return False
    fields = [item.get("field") for item in interactions if item.get("kind") == "text"]
    if not all(isinstance(field, dict) for field in fields):
        return False
    relevant = [field for field in fields if isinstance(field.get("id"), str) and field["id"] in POSTPRODUCTION_NATIVE_VALUES]
    if (not all(isinstance(field.get("expected"), str) and field.get("actual") == field["expected"]
                and field.get("stage") == "commit-requested" and field.get("commitInput") == "Tab"
                and field.get("requiresFocusExit") is True and field.get("focusLeftTarget") is True
                and field.get("ownsEditor") is False and type(field.get("window")) is int and field["window"] > 0
                for field in relevant)
        or Counter((field["id"], field["expected"]) for field in relevant) != Counter(
            (key, value) for key, values in POSTPRODUCTION_NATIVE_VALUES.items() for value in values)):
        return False
    document_windows = {field["window"] for field in relevant}
    if len(document_windows) != 1:
        return False
    drags = [item for item in interactions if item.get("kind") == "drag"
             and isinstance(item.get("id"), str) and item["id"] in {"inspector.wheel.Lift", "inspector.wheel.Gamma", "inspector.wheel.Gain",
                                   "inspector.curve.canvas", "inspector.hue-curve.canvas"}]
    if (Counter(item["id"] for item in drags) != Counter({
            "inspector.wheel.Lift": 1, "inspector.wheel.Gamma": 1, "inspector.wheel.Gain": 1,
            "inspector.curve.canvas": 4, "inspector.hue-curve.canvas": 3})
        or not all(item.get("window") in document_windows and item.get("start") == [0.5, 0.5]
                   and item.get("end") == ([0.7, 0.4] if item["id"].startswith("inspector.wheel.") else [0.5, 0.25])
                   for item in drags)):
        return False
    segments = [(item.get("id"), item.get("item")) for item in interactions
                if item.get("kind") == "segment-accessibility" and item.get("id") in (
                    "inspector.curve.channel", "inspector.hue-curve.channel")]
    expected_segments = [("inspector.curve.channel", channel) for channel in ("Y", "R", "G", "B")]
    expected_segments += [("inspector.hue-curve.channel", channel) for channel in ("Hue", "Sat", "Luma")]
    if segments != expected_segments:
        return False
    clicks = Counter(item.get("id") for item in interactions if item.get("kind") == "pointer" and isinstance(item.get("id"), str))
    if any(clicks[key] < count for key, count in {
        "inspector.transform.arrow.left.and.right": 1, "inspector.transform.arrow.up.and.down": 1,
        "inspector.adjust.bypass.Basic Correction": 2, "inspector.reset.Reset basic correction": 1,
        "inspector.wheel.level.Lift": 1, "inspector.wheel.level.Gamma": 1, "inspector.wheel.level.Gain": 1,
    }.items()):
        return False
    return all(sum(name.endswith("-finishing-" + label + ".png") for name in screenshots) == 1
               for label in POSTPRODUCTION_CAPTURE_LABELS)


def native_lut_evidence(value, interactions, screenshots):
    if (not isinstance(value, dict) or not isinstance(interactions, list)
        or not all(isinstance(item, dict) for item in interactions)
        or not isinstance(screenshots, list) or not all(isinstance(item, str) for item in screenshots)
        or value.get("readableName") != "Look.cube" or value.get("selectedIntensity") != 1
        or value.get("invalidError") != "The LUT is unreadable or its stored bytes changed. Choose a valid .cube LUT, or remove the effect."
        or not all(value.get(key) is True for key in (
            "cancelPreservedTimeline", "invalidFileVisible", "sameFilenameBytesPreserved", "intensityBypassReset",
            "nativeUndoRedo", "playerItemCompositionVerified", "nativeSaveAndReopen", "exportGradeVerified"))
        or not all(sha256_string(value.get(key)) for key in ("firstSHA256", "secondSHA256"))
        or value["firstSHA256"] == value["secondSHA256"]
        or any(value.get(prefix + "Path") != "resources/luts/" + value[prefix + "SHA256"] + ".cube"
               for prefix in ("first", "second"))):
        return False
    recovery = value.get("legacyRecovery")
    if (not isinstance(recovery, dict) or not all(recovery.get(key) is True for key in (
            "openedWithVisibleProblem", "nativeRemoveUndo", "nativeRelink", "nativeSaveAndReopen", "originalProjectPreserved",
            "replacementAbsentBeforeSave"))
        or not sha256_string(recovery.get("originalPackageSHA256Before"))
        or recovery.get("originalPackageSHA256After") != recovery.get("originalPackageSHA256Before")
        or recovery.get("replacementSHA256") != value["secondSHA256"]
        or not isinstance(recovery.get("screenshots"), list) or not recovery["screenshots"]
        or not all(isinstance(name, str) and name in screenshots for name in recovery["screenshots"])
        or not all(any(name.endswith("-" + label + ".png") for name in recovery["screenshots"])
                   for label in ("missing-on-open", "relinked"))
        or not isinstance(recovery.get("interactions"), list)
        or not all(isinstance(item, dict) for item in recovery["interactions"])):
        return False
    recovery_inputs = recovery["interactions"]
    if (not all(any(item.get("kind") == "pointer" and item.get("id") == key for item in recovery_inputs)
                for key in ("editor.lut.review", "inspector.lut.remove", "inspector.lut.relink"))
        or not all(any(item.get("kind") == "keyboard" and item.get("characters") == key for item in recovery_inputs)
                   for key in ("z", "s"))
        or not any(item.get("kind") == "file-panel" and item.get("path") == "Look.cube"
                   and item.get("selectedURLVerified") is True and item.get("nativePathEditorVerified") is True
                   for item in recovery_inputs)):
        return False
    panels = [item for item in interactions if item.get("kind") == "file-panel"
              and item.get("path") in ("Look.cube", "Invalid.cube")]
    intensity = [item.get("field") for item in interactions if item.get("kind") == "text"
                 and isinstance(item.get("field"), dict) and item["field"].get("id") == "inspector.lut.intensity"]
    clicks = Counter(item.get("id") for item in interactions if item.get("kind") == "pointer" and isinstance(item.get("id"), str))
    return ([item["path"] for item in panels] == ["Invalid.cube", "Look.cube", "Look.cube"]
        and all(item.get("selectedURLVerified") is True and item.get("nativePathEditorVerified") is True for item in panels)
        and any(item.get("kind") == "file-panel-cancel" for item in interactions)
        and [item.get("actual") for item in intensity] == ["50", "100"]
        and all(item.get("actual") == item.get("expected") and item.get("requiresFocusExit") is True
                and item.get("focusLeftTarget") is True and item.get("ownsEditor") is False
                and item.get("stage") == "commit-requested" for item in intensity)
        and clicks["inspector.adjust.bypass.LUTs"] == 2 and clicks["inspector.reset.Reset luts"] == 1
        and all(sum(name.endswith("-lut-" + label + ".png") for name in screenshots) == 1
                for label in ("invalid", "inverted", "intensity", "portable-replacement")))


def color_reference_evidence(value, output, scale):
    try:
        if not isinstance(value, dict) or value.get("scale") != scale:
            return False, []
        directory = "color-reference-" + str(round(scale * 100))
        actual = validate_color_reference(output / directory)
        if actual != value:
            return False, []
        return True, [directory + "/" + name for name in actual["screenshots"]]
    except (OSError, ValueError, KeyError, TypeError, IndexError, StopIteration):
        return False, []


def generic_nle_evidence(rows, output, scale):
    records = [row for row in rows if row.get("event") == "generic-nle"]
    completions = [row for row in rows if row.get("event") == "completed" and row.get("case") == "genericnle"]
    if (len(records) != 1 or len(completions) != 1
        or any(row.get("scale") != scale for row in records + completions)
        or any(row.get("event") == "failed" for row in rows)):
        return False, []
    row = records[0]
    screenshots = row.get("screenshots", [])
    interactions = row.get("interactions", [])
    color_valid, color_images = color_reference_evidence(row.get("colorReference"), output, scale)
    rendered_valid, rendered_images = rendered_postproduction_evidence(row.get("renderedPostproduction"), output, scale)
    valid = (rendered_valid and color_valid and row.get("requestedViewport") == [960, 640]
        and row.get("viewport") == row["requestedViewport"]
        and postproduction_control_evidence(row.get("finishingControls"))
        and postproduction_native_evidence(interactions, screenshots)
        and native_lut_evidence(row.get("nativeLUT"), interactions, screenshots)
        and row.get("decodedFrames") == 240
        and type(row.get("durationSeconds")) in (int, float) and abs(row["durationSeconds"] - 8) < 0.0001
        and type(row.get("motionPixels")) in (int, float) and row["motionPixels"] > 20
        and all(row.get(key) is True for key in (
            "nativeImport", "libraryImportDidNotInsert", "nativeSourceInsert", "nativeSplitUndoRedo",
            "nativeClipboardUndoRedo", "nativePostproduction", "nativeExportAndPoster", "visibleQC",
            "nativeSaveAndReopen", "noProductionEnrollment", "splitBoundaryVerified", "unsavedBaselineVerified"))
        and all(sha256_string(row.get(key)) for key in ("timelineSHA256", "outputSHA256", "posterSHA256"))
        and isinstance(interactions, list) and len(interactions) >= 20
        and all(any(isinstance(item, dict) and item.get("kind") == "keyboard" and item.get("characters") == key
                    for item in interactions) for key in ("k", "z", "Z", "c", "v", "s"))
        and isinstance(screenshots, list) and len(screenshots) >= 6 and len(set(screenshots)) == len(screenshots)
        and all(isinstance(name, str) and Path(name).name == name and (output / name).is_file()
                and (output / name).stat().st_size > 1000
                and (output / name).read_bytes().startswith(b"\x89PNG\r\n\x1a\n") for name in screenshots))
    return valid, (screenshots + color_images + rendered_images) if isinstance(screenshots, list) else []


def native_media_relink_evidence(value, screenshots):
    if not isinstance(value, dict) or not all(value.get(key) is True for key in (
        "cancelPreservedBindings", "incompatibleSourceRejected", "ambiguousFolderRejected", "nativeFileUndoRedo",
        "nativeFolderRelink", "identitiesAndTimelinePreserved", "exactSourceBytes", "nativeSaveAndReopen", "originalProjectPreserved")):
        return False
    inputs, images = value.get("interactions"), value.get("screenshots")
    if (not isinstance(inputs, list) or not all(isinstance(item, dict) for item in inputs)
        or not isinstance(images, list) or not all(isinstance(name, str) and name in screenshots for name in images)):
        return False
    paths = [item.get("path") for item in inputs if item.get("kind") == "file-panel"
             and item.get("selectedURLVerified") is True and item.get("nativePathEditorVerified") is True]
    return (all(name in paths for name in ("Original.mov", "Brief.txt", "Incoming"))
        and any(isinstance(name, str) and name.endswith("-ambiguous") for name in paths)
        and any(item.get("kind") == "file-panel-cancel" for item in inputs)
        and all(any(item.get("kind") == "keyboard" and item.get("characters") == key for item in inputs) for key in ("z", "Z", "s"))
        and all(any(name.endswith("-" + label + ".png") for name in images)
                for label in ("offline-source", "incompatible-source", "ambiguous-folder", "all-relinked")))


def text_captions_evidence(rows, output, scale):
    records = [row for row in rows if row.get("event") == "text-captions"]
    completed = [row for row in rows if row.get("event") == "completed" and row.get("case") == "textcaptions"]
    if (len(records) != 1 or len(completed) != 1 or any(row.get("event") == "failed" for row in rows)
        or any(row.get("scale") != scale for row in records + completed)):
        return False, []
    row = records[0]
    actions, images = row.get("interactions"), row.get("screenshots")
    if (row.get("viewport") != [960, 640] or row.get("interfaceScale") != scale or row.get("transcriptionSeam") != "source-bound-client" or row.get("liveTranscription") is not False
        or row.get("isolatedSpeechRequests") != 3 or row.get("captionStart") != 30 or row.get("captionDuration") != 45
        or not all(row.get(key) is True for key in ("nativeTitleCreationUndoRedo", "nativeTextUndo", "nativeTitleStyle",
            "playerItemCompositionTitle", "independentTextLayers", "nativeCaptionOptions", "nativeCaptionCancel",
            "nativeCaptionStaleRefusal", "nativeCaptionPlacement", "nativeFillerUndoRedo", "nativeSaveAndReopen"))
        or not isinstance(actions, list) or not all(isinstance(item, dict) for item in actions)
        or not isinstance(images, list) or len(images) != 6 or len(set(images)) != 6
        or not all(isinstance(image, str) for image in images)):
        return False, []
    pointers = [item.get("id") for item in actions if item.get("kind") == "pointer"]
    menus = {(item.get("id"), tuple(item.get("path", []))) for item in actions if item.get("kind") == "menu" and item.get("closed") is True}
    fields = [item["field"] for item in actions if item.get("kind") == "text" and isinstance(item.get("field"), dict)]
    keys = [item.get("characters") for item in actions if item.get("kind") == "keyboard"]
    required_fields = [("text.content", "Release title"), ("text.content", "Second layer"),
        ("inspector.value.Text size", "72"), ("inspector.value.Text opacity", "60"), ("inspector.value.Caption size", "36")]
    project = row.get("project")
    if not isinstance(project, str) or Path(project).name != project or not project.endswith(".ngv"):
        return False, []
    try:
        saved = json.loads((output / project / "project.json").read_text())
        clips = [clip for track in saved["tracks"] for clip in track["clips"]]
        texts = [clip for clip in clips if clip.get("mediaType") == "text"]
        text = {clip["textContent"]: clip for clip in texts}
        baseline = row.get("baseline")
        if not isinstance(baseline, str) or Path(baseline).name != baseline:
            return False, []
        original = json.loads((output / baseline).read_text())
        source_clips = [clip for track in original["tracks"] for clip in track["clips"]]
        original_unchanged = (len(source_clips) == 2 and {clip["id"] for clip in source_clips} == {"visual", "voice-clip"}
            and all(clip["startFrame"] == 0 and clip["durationFrames"] == 180 for clip in source_clips)
            and [clip for clip in clips if clip.get("mediaType") != "text"] == source_clips)
        title, caption = text["Release title"], text["HELLO WORLD."]
        persisted = (original_unchanged and len(texts) == 3 and len(text) == 3
            and sum(bool(clip.get("captionGroupId")) for clip in texts) == 1
            and text["Second layer"]["textStyle"]["fontSize"] != 72
            and text["Second layer"]["textStyle"]["alignment"] != "right" and "Second layer" in text and title["opacity"] == 0.6
            and title["textStyle"]["fontSize"] == 72 and title["textStyle"]["alignment"] == "right"
            and title["textStyle"]["background"]["enabled"] is True and title["textStyle"]["border"]["enabled"] is True
            and title["textStyle"]["shadow"]["enabled"] is False and caption["textStyle"]["fontSize"] == 36
            and caption["startFrame"] == 30 and caption["durationFrames"] == 45 and bool(caption["captionGroupId"]))
    except (OSError, ValueError, KeyError, TypeError):
        return False, []
    pending = [item.get("evidence", {}) for item in actions if item.get("kind") == "verified-state"
        and item.get("label") == "visible pending title edit"]
    visible_pending = (len(pending) == 1 and pending[0].get("documentEdited") is True
        and all(isinstance(pending[0].get(key), (int, float)) and 0 < pending[0][key] < 10000
            for key in ("textWidth", "textHeight", "glyphWidth", "glyphHeight")))
    after_save = [item.get("evidence", {}) for item in actions if item.get("kind") == "verified-state"
        and item.get("label") == "pending title edit after Save"]
    saved_pending = (len(after_save) == 1 and after_save[0].get("savedText") == "Release titleX"
        and after_save[0].get("pendingText") == "Release titleXY" and after_save[0].get("focusPreserved") is True
        and after_save[0].get("documentEdited") is True)
    valid = (persisted and visible_pending and saved_pending and pointers.count("editing.add-text") == 3 and pointers.count("captions.generate") == 3
        and any(item.get("kind") == "verified-state" and item.get("label") == "title size undo includes fitted frame"
            and isinstance(item.get("evidence"), dict)
            and set(item["evidence"]) == {"requestedFontSize", "fontSize", "restoredExactTimeline"}
            and item["evidence"]["requestedFontSize"] == 72 and type(item["evidence"]["fontSize"]) in (int, float)
            and item["evidence"]["fontSize"] == item["evidence"]["requestedFontSize"]
            and item["evidence"]["restoredExactTimeline"] is True for item in actions)
        and pointers.count("captions.cancel") == 1 and all(key in pointers for key in
            ("text.toggle.Background", "text.toggle.Border", "text.toggle.Shadow", "text.alignment", "captions.censor"))
        and keys.count("z") >= 4 and keys.count("Z") >= 2 and "s" in keys
        and all((identifier, (label,)) in menus for identifier, label in
            (("captions.source", "A1 · 1 clip"), ("captions.language", "English (United States)"), ("captions.case", "UPPERCASE"), ("captions.actions", "Remove filler words from captions")))
        and all(any(field.get("id") == identifier and field.get("expected") == value and field.get("actual") == value
            and isinstance(field.get("fontPointSize"), (int, float)) and abs(field["fontPointSize"] - 13 * scale) < 0.5
            and field.get("requiresFocusExit") is True and field.get("focusLeftTarget") is True for field in fields)
            for identifier, value in required_fields)
        and all(any(image.endswith("-" + label + ".png") for image in images) for label in
            ("styled-title", "two-title-layers", "caption-cancel", "caption-stale", "generated-captions", "caption-cleanup-undo-redo"))
        and all(Path(image).name == image and (output / image).is_file() and (output / image).stat().st_size > 1000
            and (output / image).read_bytes().startswith(b"\x89PNG\r\n\x1a\n") for image in images))
    return valid, images


def native_media_organization_evidence(row, screenshots, sources, scale):
    if not isinstance(row, dict):
        return False
    selected, unselected = row.get("selectedAssetID"), row.get("unselectedAssetID")
    actions, images = row.get("interactions"), row.get("screenshots")
    source_ids = {item["filename"]: item["id"] for item in sources}
    if (selected != source_ids.get("Original.mov") or unselected != source_ids.get("Reference.png")
        or not isinstance(selected, str) or not isinstance(unselected, str) or selected == unselected
        or row.get("directMutationRefusals") != 6 or row.get("completedProposalRefusals") != 3
        or row.get("liveAgent") is not False
        or not all(row.get(key) is True for key in ("nativeProposal", "nativeCancel", "nativeSelectiveApply",
            "nativeSingleUndoRedo", "nativeStaleRefusal", "nativeSaveAndReopen", "sourceBytesPreserved",
            "originalProjectPreserved", "stableUndoLabels"))
        or not isinstance(actions, list) or not all(isinstance(item, dict) for item in actions)
        or not isinstance(images, list) or len(images) != 4 or not all(image in screenshots for image in images)):
        return False
    pointers = [item.get("id") for item in actions if item.get("kind") == "pointer"]
    required = {"media.action.Organize": 3, "agent.task.run": 3, "agent.dialog.cancel": 2,
                "agent.dialog.confirm": 2, "media.organization.choice." + selected: 2}
    if not all(pointers.count(key) == count for key, count in required.items()):
        return False
    def positions(kind, key, value):
        return [index for index, item in enumerate(actions) if item.get("kind") == kind and item.get(key) == value]
    organize = positions("pointer", "id", "media.action.Organize")
    run = positions("pointer", "id", "agent.task.run")
    cancel = positions("pointer", "id", "agent.dialog.cancel")
    confirm = positions("pointer", "id", "agent.dialog.confirm")
    select = positions("pointer", "id", "media.organization.choice." + selected)
    undo, redo, save = [positions("keyboard", "characters", key) for key in ("z", "Z", "s")]
    rename = [index for index, item in enumerate(actions) if item.get("kind") == "context-menu"
              and item.get("id") == "media.asset." + unselected and item.get("closed") is True and item.get("path") == ["Rename"]]
    fields = [index for index, item in enumerate(actions) if item.get("kind") == "text" and isinstance(item.get("field"), dict)
              and item["field"].get("id") == "media.rename." + unselected
              and item["field"].get("expected") == "Independent edit" and item["field"].get("actual") == "Independent edit"
              and item["field"].get("requiresFocusExit") is True and item["field"].get("focusLeftTarget") is True]
    if not all(len(items) == 1 for items in (undo, redo, save, rename, fields)):
        return False
    ordered = [organize[0], run[0], cancel[0], organize[1], run[1], select[0], confirm[0], undo[0], redo[0],
               organize[2], run[2], rename[0], fields[0], select[1], confirm[1], cancel[1], save[0]]
    expected_images = {f"media-organization-{round(scale * 100)}-{label}.png" for label in
                       ("proposal", "selected-change", "applied-undo-redo", "stale-proposal")}
    return (ordered == sorted(ordered) and len(set(ordered)) == len(ordered)
        and "media.organization.choice." + unselected not in pointers and set(images) == expected_images)


def media_library_evidence(rows, output, scale):
    records = [row for row in rows if row.get("event") == "native-media-library"]
    completions = [row for row in rows if row.get("event") == "completed" and row.get("case") == "medialibrary"]
    if (len(records) != 1 or len(completions) != 1
        or any(row.get("scale") != scale for row in records + completions)
        or any(row.get("event") == "failed" for row in rows)):
        return False, []
    row = records[0]
    screenshots, sources, interactions = row.get("screenshots"), row.get("sources"), row.get("interactions")
    expected = {"Original.mov": "video", "Ambience.wav": "audio", "Reference.png": "image",
                "Brief.txt": "document", "Captions.srt": "subtitle", "Motion.json": "lottie"}
    if (row.get("viewport") != [960, 640] or row.get("effectiveScale") != scale
        or type(row.get("backingScale")) not in (int, float) or not math.isfinite(row["backingScale"]) or row["backingScale"] <= 0
        or not all(row.get(key) is True for key in (
            "nativeFolderImport", "cancelPreservedLibrary", "importDidNotInsert", "documentNotPlaceable",
            "nativeRenameUndoRedo", "originalFilenamePreserved", "nativeCopyPath", "nativeSearchAndFilter",
            "nativeSelectAll", "nativeUsedDeleteUndo", "nativeNestedMoveDeleteUndo", "nativeSaveAndReopen"))
        or not isinstance(sources, list) or len(sources) != 6 or not all(isinstance(item, dict) for item in sources)
        or not all(isinstance(item.get("filename"), str) and expected.get(item["filename"]) == item.get("type")
                   and isinstance(item.get("id"), str) and item["id"] and sha256_string(item.get("sha256")) for item in sources)
        or len({item["id"] for item in sources}) != 6 or {item["filename"] for item in sources} != set(expected)
        or not isinstance(interactions, list) or not all(isinstance(item, dict) for item in interactions)
        or not isinstance(screenshots, list) or not all(isinstance(name, str) for name in screenshots)):
        return False, []
    context_paths = [item.get("path") for item in interactions if item.get("kind") == "context-menu" and item.get("closed") is True]
    fields = [item["field"] for item in interactions if item.get("kind") == "text" and isinstance(item.get("field"), dict)]
    valid = (native_media_relink_evidence(row.get("nativeRelink"), screenshots)
        and native_media_organization_evidence(row.get("nativeOrganization"), screenshots, sources, scale)
        and all(path in context_paths for path in (["Rename"], ["Copy Path"], ["Delete"], ["Open"], ["Move to Folder", "Selected"]))
        and context_paths.count(["Delete"]) == 2
        and all(any(item.get("kind") == "keyboard" and item.get("characters") == key for item in interactions)
                for key in ("z", "Z", "a", "s"))
        and any(item.get("kind") == "file-panel-cancel" for item in interactions)
        and any(item.get("kind") == "file-panel" and item.get("path") == "Incoming"
                and item.get("selectedURLVerified") is True and item.get("nativePathEditorVerified") is True for item in interactions)
        and all(any(field.get("expected") == value and field.get("actual") == value
                    and field.get("requiresFocusExit") is True and field.get("focusLeftTarget") is True for field in fields)
                for value in ("Opening movement", "Archive", "Selected"))
        and all(any(name.endswith("-" + label + ".png") for name in screenshots) for label in (
            "six-file-types", "original-filename-search", "image-filter", "select-all", "nested-folders", "folder-delete-undo"))
        and len(set(screenshots)) == len(screenshots)
        and all(Path(name).name == name and (output / name).is_file() and (output / name).stat().st_size > 1000
                and (output / name).read_bytes().startswith(b"\x89PNG\r\n\x1a\n") for name in screenshots))
    return valid, screenshots


ANIMATION_AUDIO_VALUES = {
    "inspector.value.Opacity": ("25", "75"),
    "inspector.adjust.value.color.exposure.ev": ("-1.00", "1.00", "1.50"),
    "editing.audio.volume": ("-12.0", "-6.0"),
    "editing.audio.fade-in": ("0.50",), "editing.audio.fade-out": ("1.00",),
    "inspector.value.Speed": ("2.00",),
}
ANIMATION_AUDIO_MENUS = [
    ("editing.keyframe.opacity.30", "Hold"), ("editing.keyframe.opacity.30", "Linear"),
    ("editing.keyframe.opacity.30", "Smooth"), ("editing.keyframe.opacity.90", "Delete Keyframe"),
    ("editing.keyframe.opacity.30", "Clear Animation"),
    ("editing.keyframe.effect.color.exposure.ev.90", "Delete Keyframe"),
    ("editing.keyframe.effect.color.exposure.ev.30", "Clear Animation"), ("editing.keyframe.effect.color.exposure.ev.30", "Hold"),
    ("editing.keyframe.effect.color.exposure.ev.30", "Linear"), ("editing.keyframe.volume.30", "Linear"),
]


def animation_audio_evidence(rows, output, scale):
    import binascii
    import struct
    if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
        return False, []
    records = [row for row in rows if row.get("event") == "animation-audio"]
    completed = [row for row in rows if row.get("event") == "completed" and row.get("case") == "animationaudio"]
    if (len(records) != 1 or len(completed) != 1 or any(row.get("scale") != scale for row in records + completed)
        or any(row.get("event") == "failed" for row in rows)):
        return False, []
    row = records[0]
    inputs, images = row.get("interactions"), row.get("screenshots")
    if (row.get("requestedViewport") != [960, 640] or row.get("viewport") != row["requestedViewport"]
        or row.get("effectiveScale") != scale or not all(row.get(key) is True for key in (
        "nativeOpacityKeys", "nativeInterpolation", "nativePreviousNext", "nativeMoveDeleteClearUndo", "nativeEffectKeys",
        "nativeEffectMoveDeleteClearUndo", "nativeEffectPreviousNext", "nativeAudioInterpolation",
        "playerItemCompositionAnimation", "nativeVolumeKeys", "nativeFadesAndTempoUndo", "unselectedAudioPreserved", "nativeSaveAndReopen"))
        or not isinstance(inputs, list) or not all(isinstance(item, dict) for item in inputs)
        or not isinstance(images, list) or not all(isinstance(name, str) for name in images)):
        return False, []
    captures = row.get("screenshotEvidence")
    prefix = f"animation-audio-{int(scale * 100)}-"
    labels = ("opacity-keyframes", "effect-keyframes", "volume-and-fades")
    if (not isinstance(captures, list) or len(captures) != 3 or len(images) != 3
        or not all(isinstance(item, dict) for item in captures)
        or [item.get("filename") for item in captures] != images
        or images != [prefix + str(index) + "-" + label + ".png" for index, label in enumerate(labels)]):
        return False, []
    for item in captures:
        factor = item.get("backingScale")
        pixels = item.get("pixels")
        if (item.get("bounds") != [960, 640] or type(factor) not in (int, float) or not math.isfinite(factor)
            or not 0 < factor <= 4 or not isinstance(pixels, list) or len(pixels) != 2
            or not all(type(value) is int and value > 0 for value in pixels)
            or any(abs(value - bound * factor) > 0.5 for value, bound in zip(pixels, item["bounds"]))):
            return False, []
        path = evidence_file(output, item["filename"])
        if path is None or not 1000 < path.stat().st_size <= 64 * 1024 * 1024:
            return False, []
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != item.get("sha256") or data[:8] != b"\x89PNG\r\n\x1a\n":
            return False, []
        offset, header, image_data, ended = 8, False, False, False
        while offset + 12 <= len(data):
            size = struct.unpack_from(">I", data, offset)[0]
            if size > len(data) - offset - 12:
                return False, []
            kind = data[offset + 4:offset + 8]
            payload = data[offset + 8:offset + 8 + size]
            if binascii.crc32(kind + payload) & 0xffffffff != struct.unpack_from(">I", data, offset + 8 + size)[0]:
                return False, []
            if not header and kind != b"IHDR":
                return False, []
            if kind == b"IHDR":
                if header or size != 13 or list(struct.unpack(">II", payload[:8])) != pixels:
                    return False, []
                header = True
            if kind == b"IDAT":
                image_data = True
            offset += size + 12
            if kind == b"IEND":
                ended = size == 0 and offset == len(data)
                break
        if not header or not image_data or not ended:
            return False, []
    fields = [item.get("field") for item in inputs if item.get("kind") == "text"]
    if not all(isinstance(field, dict) and isinstance(field.get("id"), str) and isinstance(field.get("expected"), str) for field in fields):
        return False, []
    actual_values = Counter((field["id"], field["expected"]) for field in fields)
    expected_values = Counter((key, value) for key, values in ANIMATION_AUDIO_VALUES.items() for value in values)
    if (actual_values != expected_values or not all(field.get("actual") == field["expected"]
        and field.get("commitInput") == "Tab" and field.get("stage") == "commit-requested"
        and field.get("requiresFocusExit") is True and field.get("focusLeftTarget") is True and field.get("ownsEditor") is False for field in fields)):
        return False, []
    menus = [(item.get("id"), item["path"][0]) for item in inputs if item.get("kind") == "context-menu"
             and item.get("closed") is True and isinstance(item.get("path"), list) and len(item["path"]) == 1]
    pointer_ids = [item.get("id") for item in inputs if item.get("kind") == "pointer"]
    valid = (menus == ANIMATION_AUDIO_MENUS
        and all(pointer_ids.count(key) >= count for key, count in {
            "editing.keyframe.opacity.stamp": 2, "editing.effect.color.exposure.ev.stamp": 2,
            "editing.keyframe.volume.stamp": 2, "editing.keyframe.opacity.previous": 1,
            "editing.keyframe.opacity.next": 1, "editing.effect.color.exposure.ev.previous": 1,
            "editing.effect.color.exposure.ev.next": 1}.items())
        and all(any(item.get("kind") == "drag" and item.get("id") == identifier
                and item.get("start") == [0.75, 0.5] and item.get("end") == [0.5, 0.5] for item in inputs)
                for identifier in ("editing.keyframe-lane.opacity", "editing.keyframe-lane.effect.color.exposure.ev"))
        and sum(item.get("kind") == "keyboard" and item.get("characters") == "z" for item in inputs) >= 7
        and any(item.get("kind") == "keyboard" and item.get("characters") == "s" for item in inputs))
    return valid, images


def manual_generation_evidence(rows, output, scale):
    if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
        return False, []
    records = [row for row in rows if row.get("event") == "manual-generation"]
    completions = [row for row in rows if row.get("event") == "completed" and row.get("case") == "manualgeneration"]
    if (len(records) != 1 or len(completions) != 1
        or any(row.get("scale") != scale for row in records + completions)
        or any(row.get("event") == "failed" for row in rows)):
        return False, []
    row = records[0]
    inputs, images = row.get("interactions"), row.get("screenshots")
    if (row.get("viewport") != [960, 640] or row.get("effectiveScale") != scale
        or type(row.get("backingScale")) not in (int, float) or not math.isfinite(row["backingScale"]) or row["backingScale"] <= 0
        or row.get("nativeScenario") is not True or row.get("liveProvider") is not False
        or not isinstance(inputs, list) or not all(isinstance(item, dict) for item in inputs)
        or not isinstance(images, list) or not all(isinstance(name, str) for name in images)):
        return False, []
    states = domain_states(inputs)
    expected_labels = ["manual image generation uses the native reviewed request",
                       "source-only offering and native library picker", "native rerun loss is explicit"]
    if ([item.get("label") for item in states[:3]] != expected_labels
        or not all(isinstance(item.get("evidence"), dict) for item in states)):
        return False, []
    image, source, rerun = [item["evidence"] for item in states[:3]]
    discovery = image.get("discovery")
    if (not isinstance(discovery, dict) or discovery.get("liveProvider") is not False
        or discovery.get("endpointIDs") != ["fal-ai/flux/dev", "fal-ai/flux/schnell", "fal-ai/gemini-25-flash-image/edit"]
        or discovery.get("requests") != ["https://api.fal.ai/v1/models?category=" + category + "&status=active&limit=100"
                                        for category in ("text-to-image", "image-to-image")]):
        return False, []
    if (not all(sha256_string(image.get(key)) for key in ("packageID", "outputSHA256"))
        or not all(image.get(key) is True for key in ("copiedPromptMatched", "discardDidNotSubmit", "changedInputsInvalidateReview", "nativeApproval"))
        or not sha256_string(source.get("sourceSHA256")) or source.get("nativeAssignment") is not True
        or not all(isinstance(source.get(key), str) and source[key] for key in ("sourceID", "modelID"))
        or image.get("modelID") not in discovery["endpointIDs"]
        or source.get("sourceSlotBefore") != "" or source.get("sourceSlotAfter") != source["sourceID"]
        or source.get("reviewEnabledBefore") is not False or source.get("reviewEnabledAfter") is not True
        or source.get("reviewOpened") is not True or not sha256_string(source.get("reviewPackageID"))
        or source.get("reviewModelID") != source["modelID"] or source.get("reviewSourceID") != source["sourceID"]
        or source.get("intent") != "Preserve the source composition and motion."
        or any(not isinstance(item.get("modelLabel"), str) or not item["modelLabel"]
               or item.get("selectedModelID") != item.get("modelID") for item in (image, source))
        or rerun.get("faultInjection") != "missing reference asset ID in stored generation input"
        or rerun.get("injectedDirectlyIntoModel") is not True
        or rerun.get("scope") != "Test-only direct stored generation-input mutation followed by the real native Rerun action; no owner workflow or live-provider proof."
        or not all(rerun.get(key) is True for key in ("originalIntentRestored", "missingReferenceBlocked", "newRequestIsExplicit"))):
        return False, []
    fields = [item["field"] for item in inputs if item.get("kind") == "text" and isinstance(item.get("field"), dict)
        and item["field"].get("id") == "generation.media.intent"]
    intent = "A single red circle on a pale wall, static wide composition."
    if ([field.get("expected") for field in fields] != [intent, intent + " Soft side lighting.", "Preserve the source composition and motion."]
        or not all(field.get("id") == "generation.media.intent" and field.get("actual") == field["expected"]
                   and field.get("commitInput") == "Typing" and field.get("stage") == "commit-requested" for field in fields)):
        return False, []
    boundary = next(index for index, item in enumerate(inputs) if item.get("kind") == "verified-state" and item.get("label") == expected_labels[2])
    sequence = []
    ordered_ids = {"generation.media.type.Image", "generation.media.type.Video", "generation.media.review",
        "generation.media.package.details", "generation.media.package.copy-prompt", "generation.media.package.copy-package",
        "generation.media.discard", "generation.media.approve", "generation.media.pick.Source Video",
        "library.pick." + source["sourceID"], "ai-edit.rerun", "generation.media.new-request"}
    for item in inputs[:boundary + 1]:
        if item.get("kind") == "pointer" and isinstance(item.get("id"), str) and item["id"] in ordered_ids: sequence.append(("click", item["id"]))
        elif item.get("kind") == "menu" and item.get("id") == "generation.media.model": sequence.append(("menu", item["id"]))
        elif item.get("kind") == "text" and isinstance(item.get("field"), dict) and item["field"].get("id") == "generation.media.intent": sequence.append(("text", item["field"]["actual"]))
        elif item.get("kind") == "verified-state" and item.get("label") in expected_labels: sequence.append(("state", item["label"]))
    expected_sequence = [("click", "generation.media.type.Image"), ("menu", "generation.media.model"), ("text", intent)]
    expected_sequence += [("click", key) for key in ("generation.media.review", "generation.media.package.details",
        "generation.media.package.copy-prompt", "generation.media.package.copy-package")]
    expected_sequence += [("text", intent + " Soft side lighting.")]
    expected_sequence += [("click", key) for key in ("generation.media.review", "generation.media.discard", "generation.media.review",
        "generation.media.package.details", "generation.media.package.copy-package", "generation.media.approve")]
    expected_sequence += [("state", expected_labels[0]), ("click", "generation.media.type.Video"), ("menu", "generation.media.model"),
        ("text", "Preserve the source composition and motion."),
        ("click", "generation.media.pick.Source Video"), ("click", "library.pick." + source["sourceID"]),
        ("click", "generation.media.review"), ("click", "generation.media.package.details"),
        ("click", "generation.media.package.copy-package"), ("click", "generation.media.discard"), ("state", expected_labels[1]),
        ("click", "ai-edit.rerun"), ("click", "ai-edit.rerun"), ("click", "generation.media.new-request"), ("state", expected_labels[2])]
    if sequence != expected_sequence:
        return False, []
    pointers = Counter(item.get("id") for item in inputs if item.get("kind") == "pointer" and isinstance(item.get("id"), str))
    models = [item for item in inputs if item.get("kind") == "menu" and item.get("id") == "generation.media.model"]
    valid = (all(pointers[key] == count for key, count in {
        "generation.media.type.Image": 1, "generation.media.type.Video": 1, "generation.media.review": 4,
        "generation.media.package.details": 3, "generation.media.package.copy-prompt": 1,
        "generation.media.package.copy-package": 3, "generation.media.discard": 2, "generation.media.approve": 1,
        "generation.media.pick.Source Video": 1, "library.pick." + source["sourceID"]: 1,
        "ai-edit.rerun": 3, "generation.media.new-request": 1}.items())
        and len(models) == 2 and all(item.get("closed") is True and isinstance(item.get("path"), list)
            and len(item["path"]) == 1 and isinstance(item["path"][0], str) and item["path"][0] for item in models)
        and [item["path"] for item in models] == [[image["modelLabel"]], [source["modelLabel"]]]
        and len(images) == 14 and len(set(images)) == 14
        and manual_generation_extended_evidence(row, output)
        and all(any(name.endswith("-" + label + ".png") for name in images) for label in
                ("request-before-approval", "source-only-model-before-assignment", "missing-rerun-reference-visible"))
        and all((path := evidence_file(output, name)) is not None and path.stat().st_size > 1000
                and path.read_bytes().startswith(b"\x89PNG\r\n\x1a\n") for name in images))
    return valid, images


def legacy_location_evidence(rows, output, scale):
    found = [row for row in rows if row.get("event") == "legacy-location-mapping"]
    if len(found) != 1:
        return False, []
    row = found[0]
    ids = ["main_street", "sheriff_office", "desert_cliff"]
    images = [f"scale-{round(scale * 100)}-legacy-locations-{location}.png" for location in ids]
    mappings = row.get("renderedMappings")
    if not isinstance(mappings, list) or len(mappings) != 3:
        return False, []
    for mapping, location, count in zip(mappings, ids, [9, 9, 8]):
        expected = [f"{location}_angle_{number}" for number in range(1, count + 1)]
        text = "".join(c for c in mapping.get("recognizedText", "").lower() if not c.isspace() and c != "_")
        frame = mapping.get("frame", {})
        if (mapping.get("location") != location or mapping.get("settings") != expected
            or "storyboardsettings" not in text or not all(item.replace("_", "") in text for item in expected)
            or not all(type(frame.get(key)) in (int, float) and frame[key] > 0 for key in ("width", "height"))):
            return False, []
    viewport = row.get("viewport", {})
    valid = (row.get("scale") == scale and viewport.get("width") == 960 and viewport.get("height") == 640
        and row.get("writer") == "write_bible" and row.get("nativeApproval") == "pipeline.overview.approve.bible"
        and row.get("bothSideColumnsOpen") is True and row.get("storyboardApprovalUnchanged") is True
        and sha256_string(row.get("storyboardSHA256Before"))
        and row.get("storyboardSHA256After") == row["storyboardSHA256Before"] and row.get("nextPhase") == "shotlist"
        and row.get("legacyPackGateExercised") is False and row.get("screenshots") == images
        and all((output / name).is_file() and (output / name).stat().st_size > 1000
            and (output / name).read_bytes().startswith(b"\x89PNG\r\n\x1a\n") for name in images))
    return valid, images


def planning_evidence(rows, output, scale):
    plans = [row for row in rows if row.get("event") == "production-planning"]
    completions = [row for row in rows if row.get("event") == "completed" and row.get("case") == "planning"]
    if (len(plans) != 1 or len(completions) != 1
        or any(row.get("scale") != scale for row in plans + completions)
        or any(row.get("event") == "failed" for row in rows)):
        return False, []
    plan = plans[0]
    expected_images = [f"scale-{round(scale * 100)}-planning-{name}.png" for name in (
        "script", "missing-sketch", "sketches", "animatic", "approval-with-activity", "shot-planning")]
    def rect(value):
        values = [value.get(key) for key in ("x", "y", "width", "height")] if isinstance(value, dict) else []
        return values if len(values) == 4 and all(type(v) in (int, float) for v in values) and values[2] > 0 and values[3] > 0 else None
    approval, activity = rect(plan.get("approvalFrame")), rect(plan.get("activityFrame"))
    valid = (plan.get("workflow") == "core.production.v2"
        and all(plan.get(key) is True for key in (
            "actualToolWriters", "nativeScriptEdit", "approvableWithoutSketch", "nativeSketchAssignment",
            "animaticPlayedAndPaused", "activityDoesNotCoverApproval", "nativeApprovalAdvancedPhase", "shotIDsPreserved"))
        and plan.get("scriptRevision") == 2 and isinstance(plan.get("storyboardFingerprint"), str) and plan["storyboardFingerprint"]
        and sha256_string(plan.get("assignedSketchSHA256")) and plan.get("shownSketchSHA256") == plan["assignedSketchSHA256"]
        and type(plan.get("playedTick")) is int and plan["playedTick"] > 0
        and approval is not None and activity is not None
        and not (approval[0] < activity[0] + activity[2] and activity[0] < approval[0] + approval[2]
                 and approval[1] < activity[1] + activity[3] and activity[1] < approval[1] + approval[3])
        and plan.get("phaseAfterApproval") == "shot_planning"
        and plan.get("approvedPhases") == ["project_init", "brief", "production_design", "treatment", "script", "storyboard"]
        and plan.get("generatedSketchesTested") is False
        and plan.get("screenshots") == expected_images
        and all((output / name).is_file() and (output / name).stat().st_size > 1000
                and (output / name).read_bytes().startswith(b"\x89PNG\r\n\x1a\n") for name in expected_images))
    legacy_valid, legacy_images = legacy_location_evidence(rows, output, scale)
    if not valid or not legacy_valid:
        return False, []
    from artifact_document_evidence import validate
    directory = f"scale-{round(scale * 100)}-artifact-document"
    try:
        document = validate(output / directory, expected_scale=scale)
        if plan.get("artifactDirectory") != directory or plan.get("artifactDocument") != document:
            return False, []
        return True, expected_images + legacy_images + [str(Path(directory) / name) for name in document["native"]["screenshots"]]
    except (KeyError, TypeError, ValueError, OSError):
        return False, []


MUSICVIDEO_V2_PHASES = ["project_init", "analysis", "brief", "production_design", "treatment", "script",
                       "storyboard", "shot_planning", "bible", "shotlist", "sanity", "frames", "render_review", "render"]
CORE_V2_PHASES = [phase for phase in MUSICVIDEO_V2_PHASES if phase != "analysis"]
V2_ARTIFACTS = ["Project", "Analysis", "Project Brief", "Production Design", "Treatment", "Script", "Storyboard",
                "Shot Planning", "References", "Shot List", "Review", "Review", "Render Review", "Review"]


def evidence_file(directory, name):
    if not isinstance(name, str) or not name or Path(name).is_absolute() or ".." in Path(name).parts:
        return None
    path = directory / name
    return path if path.is_file() and path.resolve().is_relative_to(directory.resolve()) else None


def valid_v2_gates(rows, kind):
    return valid_v2_gate_rows(rows, kind, MUSICVIDEO_V2_PHASES if kind == "musicvideo" else CORE_V2_PHASES)


def valid_v2_gate_rows(rows, kind, phases):
    """The native approvals of exactly `phases`, in order, each bound to its artifact, gate change and handoff."""
    expected = MUSICVIDEO_V2_PHASES if kind == "musicvideo" else CORE_V2_PHASES
    if (not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows)
            or [row.get("phase") for row in rows] != list(phases) or not set(phases) <= set(expected)):
        return False
    for row in rows:
        index = expected.index(row["phase"])
        next_phase = expected[index + 1] if index + 1 < len(expected) else "complete"
        if (row.get("nextPhase") != next_phase or row.get("approvedPersisted") is not True or row.get("handoffHidden") is not True
            or row.get("approvalState") != "approved" or not sha256_string(row.get("artifactSHA256"))
            or ((kind != "musicvideo" or row["phase"] != "project_init") and not sha256_string(row.get("lineageSHA256")))
            or not all(sha256_string(row.get(key)) for key in ("gatesBeforeSHA256", "gatesAfterSHA256"))
            or row["gatesBeforeSHA256"] == row["gatesAfterSHA256"]):
            return False
        if kind == "musicvideo":
            if (row.get("artifactTitle") != V2_ARTIFACTS[index]
                or row.get("handoffPhase") != next_phase or row.get("surface") != "production"
                or row.get("selectedPhaseAfter") != ("render" if next_phase == "complete" else next_phase)
                or row.get("controlID") != "agent.gate.approve" or row.get("openControlID") != "agent.gate.show-phase" or not valid_review_binding(row)
                or row.get("openedFromPhase") not in expected or row["openedFromPhase"] == row["phase"]
                or not all(row.get(key) is True for key in ("blockedBeforeApproval", "readyBeforeClick", "handoffHidden"))
                or not row.get("blockedReason") or not sha256_string(row.get("artifactSHA256"))
                or row.get("packagedInstructions") is not (next_phase != "complete")
                or (row.get("handoffInstructionsSHA256") is not None if next_phase == "complete"
                    else not sha256_string(row.get("handoffInstructionsSHA256")))
                or not isinstance(row.get("screenshots"), list) or len(row["screenshots"]) != 3):
                return False
            try:
                uuid.UUID(row.get("handoffTurnID", ""))
            except (ValueError, TypeError, AttributeError):
                return False
    return kind != "musicvideo" or len({row["handoffTurnID"] for row in rows}) == len(rows)



def analysis_remeasurement_evidence(rows, output, scale):
    from analysis_remeasurement_owner_evidence import validate
    candidates = [row for row in rows if row.get("event") == "analysis-remeasurement-owner"]
    complete = [row for row in rows if row.get("event") == "completed" and row.get("case") == "analysis"]
    started = [row for row in rows if row.get("event") == "started" and row.get("case") == "analysis"]
    name = f"scale-{round(scale * 100)}-analysis-owner"
    if (len(candidates) != 1 or len(complete) != 1 or len(started) != 1
        or started[0].get("restorationIgnored") is not True or started[0].get("scale") != scale
        or candidates[0].get("scale") != scale or complete[0].get("scale") != scale
        or candidates[0].get("evidenceDirectory") != name or any(row.get("event") == "failed" for row in rows)):
        return False, []
    try:
        result = validate(output / name, expected_scale=scale)
        if any(candidates[0].get(key) != value for key, value in result.items()):
            return False, []
        return True, [str(Path(name) / image) for image in result["screenshots"]]
    except (KeyError, TypeError, ValueError, OSError, AttributeError, OverflowError):
        return False, []


def ledger_owner_evidence(rows, output, scale):
    from ledger_attribute_owner_evidence import validate
    candidates = [row for row in rows if row.get("event") == "ledger-owner"]
    complete = [row for row in rows if row.get("event") == "completed" and row.get("case") == "ledger"]
    started = [row for row in rows if row.get("event") == "started" and row.get("case") == "ledger"]
    name = f"scale-{round(scale * 100)}-ledger"
    if (len(candidates) != 1 or len(complete) != 1 or len(started) != 1
        or started[0].get("restorationIgnored") is not True or started[0].get("scale") != scale
        or candidates[0].get("scale") != scale or complete[0].get("scale") != scale
        or candidates[0].get("evidenceDirectory") != name or any(row.get("event") == "failed" for row in rows)):
        return False, []
    try:
        result = validate(output / name, expected_scale=scale)
        if any(candidates[0].get(key) != value for key, value in result.items()):
            return False, []
        return True, [str(Path(name) / image) for image in result["native"]["screenshots"]]
    except (KeyError, TypeError, ValueError, OSError, AttributeError, OverflowError):
        return False, []


def caption_revision_evidence(rows, output, scale):
    from caption_revision_evidence import validate
    from production_frames_owner_evidence import read
    candidates = [row for row in rows if row.get("event") == "caption-revision-owner"]
    complete = [row for row in rows if row.get("event") == "completed" and row.get("case") == "captionrevision"]
    started = [row for row in rows if row.get("event") == "started" and row.get("case") == "captionrevision"]
    name = f"scale-{round(scale * 100)}-caption-revision"
    if (len(candidates) != 1 or len(complete) != 1 or len(started) != 1
        or started[0].get("restorationIgnored") is not True or candidates[0].get("scale") != scale
        or complete[0].get("scale") != scale or candidates[0].get("evidenceDirectory") != name
        or any(row.get("event") == "failed" for row in rows)):
        return False, []
    try:
        directory = output / name
        validate(directory, expected_scale=scale)
        native = json.loads(read(directory, "result.json"))
        if any(candidates[0].get(key) != value for key, value in native.items()):
            return False, []
        images = native["screenshots"] + [str(Path("translation") / image) for image in native["translation"]["screenshots"]]
        return True, [str(Path(name) / image) for image in images]
    except (KeyError, TypeError, ValueError, OSError, AttributeError, OverflowError):
        return False, []


def production_contract_owner_evidence(rows, output, scale, scenario):
    import importlib
    definitions = {
        "chronologynegative": ("production_chronology_owner_evidence", "chronology-owner.json"),
        "sanitynegative": ("production_sanity_owner_evidence", "sanity-owner.json"),
        "animatedstill": ("production_animated_still_owner_evidence", "animated-still-owner.json"),
    }
    candidates = [row for row in rows if row.get("event") == "production-contract-owner" and row.get("case") == scenario]
    complete = [row for row in rows if row.get("event") == "completed" and row.get("case") == scenario]
    name = f"scale-{round(scale * 100)}-contract-" + scenario
    if (len(candidates) != 1 or len(complete) != 1 or complete[0].get("scale") != scale
        or candidates[0].get("scale") != scale or candidates[0].get("evidenceDirectory") != name
        or any(row.get("event") == "failed" for row in rows)):
        return False, []
    try:
        module, progress_file = definitions[scenario]
        importlib.import_module(module).validate(output / name)
        progress = json.loads((output / name / progress_file).read_text())
        screenshots = progress["screenshots"]
        if not screenshots or any(Path(image).name != image or not (output / name / image).read_bytes().startswith(b"\x89PNG\r\n\x1a\n") for image in screenshots):
            return False, []
        return True, [str(Path(name) / image) for image in screenshots]
    except (KeyError, TypeError, ValueError, OSError, AttributeError):
        return False, []


def chronology_negative_evidence(rows, output, scale):
    return production_contract_owner_evidence(rows, output, scale, "chronologynegative")


def sanity_negative_evidence(rows, output, scale):
    return production_contract_owner_evidence(rows, output, scale, "sanitynegative")


def animated_still_evidence(rows, output, scale):
    return production_contract_owner_evidence(rows, output, scale, "animatedstill")


def source_video_owner_evidence(rows, output, scale, scenario):
    from production_source_video_owner_evidence import validate
    kinds = {"aienhanced": "aiEnhanced", "framecontinuation": "frameContinuation", "nativeextension": "nativeExtension"}
    name = f"scale-{round(scale * 100)}-source-" + scenario
    owner = [row for row in rows if row.get("event") == "production-source-owner" and row.get("case") == scenario]
    complete = [row for row in rows if row.get("event") == "completed" and row.get("case") == scenario]
    if (len(owner) != 1 or len(complete) != 1 or owner[0].get("scale") != scale
        or complete[0].get("scale") != scale or owner[0].get("evidenceDirectory") != name
        or any(row.get("event") == "failed" for row in rows)):
        return False, []
    try:
        validate(output / name, kinds[scenario])
        progress = json.loads((output / name / ("source-owner-" + kinds[scenario] + ".json")).read_text())
        images = progress["screenshots"]
        if not images or any(Path(image).name != image or not (output / name / image).read_bytes().startswith(b"\x89PNG\r\n\x1a\n") for image in images):
            return False, []
        return True, [str(Path(name) / image) for image in images]
    except (KeyError, TypeError, ValueError, OSError, AttributeError):
        return False, []


def ai_enhanced_owner_evidence(rows, output, scale):
    return source_video_owner_evidence(rows, output, scale, "aienhanced")


def frame_continuation_owner_evidence(rows, output, scale):
    return source_video_owner_evidence(rows, output, scale, "framecontinuation")


def native_extension_owner_evidence(rows, output, scale):
    return source_video_owner_evidence(rows, output, scale, "nativeextension")


def frames_owner_evidence(rows, output, scale):
    from production_frames_owner_evidence import validate
    candidates = [row for row in rows if row.get("event") == "production-frames-owner"]
    complete = [row for row in rows if row.get("event") == "completed" and row.get("case") == "frames"]
    name = f"scale-{round(scale * 100)}-frames-owner"
    if (len(candidates) != 1 or len(complete) != 1 or complete[0].get("scale") != scale
        or candidates[0].get("scale") != scale or candidates[0].get("evidenceDirectory") != name
        or any(row.get("event") == "failed" for row in rows)):
        return False, []
    row = candidates[0]
    from production_technical_owner_evidence import validate as validate_technical
    valid = validate(row, output / name, scale) and validate_technical(row.get("nativeEvidence", {}), output / name, require_conditioning=True)
    return valid, [str(Path(name) / image) for image in row.get("nativeEvidence", {}).get("screenshots", [])] if valid else []


def owner_evidence(rows, output, scale, kind, performance=False):
    event = "production-v2-performance" if performance else "production-v2-owner"
    candidates = [row for row in rows if row.get("event") == event and row.get("workflow") == kind]
    case = "performance" if performance else "filmreview" if kind == "musicvideo" else "corefilmreview"
    complete = [row for row in rows if row.get("event") == "completed" and row.get("case") == case]
    if (len(candidates) != 1 or len(complete) != 1 or complete[0].get("scale") != scale
        or any(row.get("event") == "failed" for row in rows)):
        return False, []
    row = candidates[0]
    name = f"scale-{round(scale * 100)}-owner-v2-{kind}" + ("-performance" if performance else "")
    directory = output / name
    from production_frames_owner_evidence import validate_auto_sketches
    if not validate_auto_sketches(row.get("nativeEvidence", {}), directory):
        return False, []
    if kind == "core":
        from production_technical_owner_evidence import validate as validate_technical
        if not validate_technical(row.get("nativeEvidence", {}), directory):
            return False, []
    from production_take_repair_evidence import validate as validate_repair
    if not validate_repair(row.get("nativeEvidence", {}), directory):
        return False, []
    intake_images = []
    if kind == "core":
        from core_startup_owner_evidence import validate as validate_core_startup
        try:
            intake_images += validate_core_startup(directory, row, scale)
        except (KeyError, TypeError, ValueError, OSError, AttributeError):
            return False, []
    if kind == "musicvideo":
        from musicvideo_intake_evidence import validate as validate_intake
        from native_new_musicvideo_evidence import validate as validate_new_musicvideo
        try:
            intake_images = ["startup/" + image for image in validate_new_musicvideo(directory / "startup", row.get("startup", {}), scale)]
            intake_images += ["startup/" + image for image in validate_intake(directory / "startup", row.get("startup", {}))]
            from playback_reanalysis_evidence import validate as validate_playback_reanalysis
            analysis_gates = [dict(gate) for gate in row.get("nativeGateApprovals", []) if gate.get("phase") == "analysis"]
            if len(analysis_gates) != 1:
                return False, []
            gate_images = analysis_gates[0].get("screenshots")
            if not isinstance(gate_images, list) or len(gate_images) != 3:
                return False, []
            local_images = []
            for image in gate_images:
                if not isinstance(image, str) or not image.startswith("startup/"):
                    return False, []
                local = image.removeprefix("startup/")
                if not local or Path(local).name != local or local in (".", "..") or "\\" in local:
                    return False, []
                local_images.append(local)
            analysis_gates[0]["screenshots"] = local_images
            intake_images += ["startup/" + image for image in validate_playback_reanalysis(directory / "startup", analysis_gates, scale)]
        except (KeyError, TypeError, ValueError, OSError, AttributeError):
            return False, []
        from pattern_recommendations_evidence import validate as validate_patterns
        if row.get("patternEvidenceDirectory") != "patterns":
            return False, []
        try:
            validate_patterns(directory / "patterns")
        except (KeyError, TypeError, ValueError, OSError, AttributeError):
            return False, []
    if (row.get("scale") != scale or row.get("evidenceDirectory") != name
        or row.get("phases") != (MUSICVIDEO_V2_PHASES if kind == "musicvideo" else CORE_V2_PHASES)
        or row.get("viewport") != {"width": 960, "height": 640, "textScale": scale}
        or row.get("executionFixture") != "mixed_generated_imported"
        or not owner_planning_evidence(row, generated=True)
        or not valid_v2_gates(row.get("nativeGateApprovals"), kind)):
        return False, []
    canonical = row.get("canonicalSHA256", {})
    delivery = row.get("delivery", {})
    decoded = delivery.get("decodedMedia", {})
    native = row.get("nativeEvidence", {})
    interactions = native.get("interactions", [])
    if (not canonical or not all(sha256_string(value) for value in canonical.values())
        or not film_delivery_evidence(directory, delivery)
        or not all(sha256_string(delivery.get(key)) for key in ("reviewFilmSHA256", "styleFingerprint", "outputSHA256", "posterSHA256"))
        or delivery.get("styleFindingCount", 0) < 1 or not delivery.get("reviewedBoundaries")
        or decoded.get("verifiedShots", 0) < 2 or decoded.get("verifiedFrames") != 3 * decoded.get("verifiedShots", 0)
        or decoded.get("verifiedAudioClips", 0) < 1 or decoded.get("decodedAudioSamples", 0) < 48_000
        or decoded.get("audioCorrelation", 0) < 0.98 or decoded.get("audioRMS", 0) <= 0.001
        or not isinstance(interactions, list) or not all(isinstance(value, dict) for value in interactions)):
        return False, []
    pointers = {item.get("id") for item in interactions if item.get("kind") == "pointer"}
    required_controls = {"script.scene.apply", "storyboard.edit.apply", "storyboard.undo", "storyboard.redo",
                         "storyboard.native-sketch.confirm", "animatic.play", "storyboard.view", "render-review.record-native", "generation-batch.approve",
                         "take.record-pass", "take.save", "take.use", "take.range.play", "take.range.save", "take.range.add",
                         "take.repair.save", "take.repair.continue", "production.assembly.keep", "production.assembly.rebuild",
                         "production.assembly.build", "sequence.build", "sequence.play", "sequence.pause", "sequence.whole",
                         "sequence.inspect-boundary", "sequence.adjacent", "sequence.record", "style.begin", "style.record",
                         "export.start", "export.artwork.frame", "export.artwork.remove", "export.qc.recheck"}
    states = {item.get("label"): item.get("evidence", {}) for item in interactions if item.get("kind") == "verified-state"}
    expected_states = {"native Script revision", "multiple moments with native Undo and Redo", "native shot reference",
                       "native sketch assignment", "two moments within one shot", "native source range", "native Shot Planning Undo and Redo",
                       "reference-only Frames contract", "native pre-render inspection", "inspected direction bound to submission", "real HTTP generation approved natively",
                       "native take repair stop and rescue", "native assembly drift keep cancel rebuild",
                       "native whole-take selection", "native reviewed range selected and inserted", "native production assembly",
                       "complete native film playback", "complete native take playback", "complete compiled direction inspected",
                       "native timeline style", "native delivery byte changes rejected", "actual exported movie and poster"}
    rebuild_decisions = []
    for index, item in enumerate(interactions):
        if item.get("kind") == "pointer" and item.get("id") == "production.assembly.rebuild":
            dialog = next((row for row in interactions[index + 1:] if row.get("kind") == "verified-state"
                           and row.get("label") == "native-dialog-pointer"), {})
            rebuild_decisions.append(dialog.get("evidence", {}).get("title"))
    if (not required_controls.issubset(pointers) or not expected_states.issubset(states)
        or rebuild_decisions != ["Cancel", "Rebuild production cut"]
        or states["native delivery byte changes rejected"] != delivery.get("outputChangeRejection")
        or states["reference-only Frames contract"].get("generatedFrameClaim") is not False
        or states["reference-only Frames contract"].get("requiredFrameRoles") != []
        or not states["native reviewed range selected and inserted"].get("reviewID")
        or states["native reviewed range selected and inserted"].get("selectedRangeIDAfterUndo") != states["native reviewed range selected and inserted"]["reviewID"]
        or states["native whole-take selection"].get("passes") != ["identity", "continuity", "timing", "camera", "audio", "style"]
        or states["native whole-take selection"].get("rejectedSelectionBlocked") is not True
        or states["complete native take playback"].get("input") != "nativePointer"
        or not sha256_string(states["inspected direction bound to submission"].get("promptSHA256"))
        or states["inspected direction bound to submission"].get("promptSHA256") != states["complete compiled direction inspected"].get("textSHA256")
        or not sha256_string(states["inspected direction bound to submission"].get("reviewFingerprint"))
        or states["inspected direction bound to submission"].get("reviewFingerprint") != states["native pre-render inspection"].get("fingerprint")
        or not any(item.get("kind") == "save-panel" and item.get("exactURLVerified") is True for item in interactions)
        or not any(item.get("kind") == "visible-group" and item.get("frames") for item in interactions)):
        return False, []
    animatic = states["two moments within one shot"]
    if (not all(animatic.get(key) is True for key in ("playingWhenLeaving", "stoppedAfterLeaving", "playbackDetached"))
        or any(type(animatic.get(key)) is not int for key in ("stoppedTick", "endTick"))
        or not 0 <= animatic["stoppedTick"] < animatic["endTick"]
        or [item.get("id") for item in interactions if item.get("kind") == "pointer"
            and item.get("id") in ("animatic.play", "storyboard.view")] != ["animatic.play", "storyboard.view"]
        or not any(name.endswith("animatic-left-stopped.png") for name in native.get("screenshots", []))):
        return False, []
    repair, drift = states["native take repair stop and rescue"], states["native assembly drift keep cancel rebuild"]
    if (not all(repair.get(key) is True for key in ("invalidLimitBlocked", "staleContinuationBlocked", "actualGenerationGuardBlocked"))
        or not all(sha256_string(repair.get(key)) for key in ("stopSHA256", "rescueSHA256", "reviewSHA256"))
        or repair["stopSHA256"] == repair["rescueSHA256"]
        or any(type(repair.get(key)) is not int for key in ("providerRequestsBefore", "providerRequestsAfter", "spendEventsBefore", "spendEventsAfter"))
        or repair["providerRequestsBefore"] != repair["providerRequestsAfter"] or repair["spendEventsBefore"] != repair["spendEventsAfter"]
        or not all(drift.get(key) is True for key in ("keepPreservedTimeline", "cancelPreservedTimeline", "rebuildRestoredPlan", "gatesUnchanged"))
        or drift.get("editedOpacity") != 0.5 or not drift.get("editedClipID")
        or len(set(drift.get("rebuiltClipIDs", []))) < 2):
        return False, []
    for key in ("owner-v2-film.mp4", "owner-v2-film.poster.png", "owner-v2-film-review.json", "owner-v2-delivery.json",
                "owner-v2-finished-evidence.json", native.get("progress")):
        if evidence_file(directory, key) is None:
            return False, []
    movie = evidence_file(directory, delivery.get("movie"))
    if movie is None or hashlib.sha256(movie.read_bytes()).hexdigest() != delivery["outputSHA256"]:
        return False, []
    poster = directory / "owner-v2-film.poster.png"
    if hashlib.sha256(poster.read_bytes()).hexdigest() != delivery["posterSHA256"]:
        return False, []
    try:
        attempt = json.loads((directory / "owner-v2-delivery.json").read_text())
        review_path = directory / "owner-v2-film-review.json"
        review = json.loads(review_path.read_text())
        finished = json.loads((directory / "owner-v2-finished-evidence.json").read_text())
        if (attempt.get("schema") != "delivery-attempt/v1" or attempt.get("status") != "succeeded"
            or attempt.get("output_sha256") != delivery["outputSHA256"]
            or attempt.get("output_byte_count") != movie.stat().st_size
            or attempt.get("probe_qc", {}).get("passed") is not True
            or "sequence_review_sha256" in attempt
            or finished["schema"] != "production-finished-evidence/v1"
            or not sha256_string(finished["timelineSHA256"])
            or finished["timelineSHA256"] != attempt["finished_timeline_sha256"]
            or finished["review"]["path"] != "reviews/sequence/current.v2.json"
            or finished["review"]["sha256"] != hashlib.sha256(review_path.read_bytes()).hexdigest()
            or attempt.get("finished_timeline_sha256") != review.get("timeline", {}).get("sha256")
            or review.get("schema") != "production-sequence-review/v2"
            or review.get("wholePlaybackCompleted") is not True or review.get("adjacentPairCompleted") is not True
            or review.get("cutFrames") != delivery["reviewedBoundaries"]
            or review.get("reel", {}).get("sha256") != delivery["reviewFilmSHA256"]
            or canonical.get("reviews/sequence/current.v2.json") != hashlib.sha256(review_path.read_bytes()).hexdigest()
            or len(review.get("findings", [])) != len(delivery["reviewedBoundaries"]) + 1):
            return False, []
    except (KeyError, OSError, ValueError, TypeError, AttributeError):
        return False, []
    if kind == "musicvideo":
        cover = row.get("cover", {})
        from production_picture_finishing_evidence import validate as validate_picture_finishing
        try:
            validate_picture_finishing(native, directory, delivery, review, attempt)
        except (KeyError, TypeError, ValueError, OSError, AttributeError):
            return False, []
        from production_cover_owner_evidence import validate as validate_cover
        if not validate_cover(native, directory, cover):
            return False, []
        if (not all(cover.get(key) is True for key in ("nativeCoverEntry", "nativeFormatSubjectModel", "nativeCoverSpendApproval",
                "actualCoverDownloadedAndPreviewed", "nativeKeepDecision", "typographyExplicitlyDeclined", "pipelineUnchanged"))
            or not sha256_string(cover.get("sha256")) or "native optional cover completed" not in states
            or not {"export.cover.start", "agent.dialog.confirm"}.issubset(pointers)
            or not {"native additional Music Video audio", "native Music Video audio preserved by assembly", "original Music Video song occurs once", "actual Music Video visual arc compiled"}.issubset(states)
            or states.get("actual Music Video visual arc compiled", {}).get("providerPromptMatched") is not True
            or not all(states.get("actual Music Video visual arc compiled", {}).get(key) for key in ("sectionID", "visualFunction", "changeExplanation"))
            or not sha256_string(states.get("actual Music Video visual arc compiled", {}).get("compiledSHA256"))
            or decoded.get("verifiedAudioClips", 0) < 2):
            return False, []
    try:
        from production_bible_entity_evidence import validate as validate_bible_entities
        validate_bible_entities(native, directory)
    except (KeyError, TypeError, ValueError, OSError, AttributeError, ImportError):
        return False, []
    from production_object_context_evidence import validate_owner as validate_object_context
    try:
        context_entries = validate_object_context(directory / "object-context", row, expected_scale=scale)
        context_images = [str(Path("object-context") / f"object-context-{int(entry['scale'] * 100)}" / image)
            for entry in context_entries for image in entry["screenshots"]]
    except (KeyError, TypeError, ValueError, OSError, AttributeError):
        return False, []
    images = native.get("screenshots", []) + [image for gate in row["nativeGateApprovals"] for image in gate.get("screenshots", [])] + intake_images + context_images
    if not images or len(images) != len(set(images)):
        return False, []
    for image in images:
        path = evidence_file(directory, image)
        if path is None or path.stat().st_size <= 1000 or not path.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
            return False, []
    return True, [str(Path(name) / image) for image in images]


def filmreview_evidence(rows, output, scale):
    return owner_evidence(rows, output, scale, "musicvideo")


def corefilmreview_evidence(rows, output, scale):
    return owner_evidence(rows, output, scale, "core")


def performance_role_evidence(rows, output, scale):
    from production_performance_role_evidence import validate
    candidates = [row for row in rows if row.get("event") == "production-performance-roles"]
    completed = [row for row in rows if row.get("event") == "completed" and row.get("case") == "performanceroles"]
    name = f"scale-{round(scale * 100)}-performance-roles"
    if (len(candidates) != 1 or len(completed) != 1 or completed[0].get("scale") != scale
            or candidates[0].get("scale") != scale or candidates[0].get("evidenceDirectory") != name
            or any(row.get("event") == "failed" for row in rows)):
        return False, []
    try:
        evidence = validate(output / name)
        if evidence["viewport"]["textScale"] != scale or any(candidates[0].get(key) != value for key, value in evidence.items()):
            return False, []
    except (KeyError, TypeError, ValueError, OSError, AttributeError):
        return False, []
    images = evidence["native"]["screenshots"] + evidence["reopenedNative"]["screenshots"]
    return True, [str(Path(name) / image) for image in images]


def performance_evidence(rows, output, scale):
    from production_performance_evidence import validate
    valid, images = owner_evidence(rows, output, scale, "musicvideo", performance=True)
    if not valid:
        return False, []
    row = next(row for row in rows if row.get("event") == "production-v2-performance")
    return (True, images) if validate(row, output / row["evidenceDirectory"], evidence_file, sha256_string) else (False, [])


def activity_evidence(rows, output, scale):
    activity = [row for row in rows if row.get("event") == "production-activity"]
    if len(activity) != 1:
        return False, []
    row = activity[0]
    decisions = row.get("decisions", [])
    if (row.get("scale") != scale
        or not all(row.get(key) is True for key in ("inspectorRestored", "preferencesPreserved", "workspaceTransitions"))
        or row.get("minimumViewport", {}).get("width") != 960
        or row.get("minimumViewport", {}).get("height") != 640
        or not isinstance(row.get("expectedInspectorShotID"), str) or not row["expectedInspectorShotID"].startswith("shot-")
        or row.get("restoredInspectorShotID") != row["expectedInspectorShotID"]
        or [item.get("operation") for item in decisions] != ["decline", "approve", "rewind"]
        or [item.get("phase") for item in decisions] != ["storyboard", "storyboard", "storyboard"]
        or [item.get("nextPhaseAfter") for item in decisions] != ["storyboard", "shot_planning", "storyboard"]):
        return False, []

    def rect(value):
        if not isinstance(value, dict):
            return None
        values = [value.get(key) for key in ("x", "y", "width", "height")]
        if any(type(v) not in (int, float) or not math.isfinite(v) for v in values):
            return None
        x, y, width, height = values
        return values if x >= 0 and y >= 0 and width > 0 and height > 0 and x + width <= 960 and y + height <= 640 else None

    for item in decisions:
        if (not all(item.get(key) is True for key in ("activityStayedOpen", "disjointControls", "nativeClick"))
            or item.get("controlID") != ("agent.gate.decline" if item["operation"] == "decline" else "agent.gate.approve")
            or not all(sha256_string(item.get(key)) for key in ("gatesBeforeSHA256", "gatesAfterSHA256"))
            or (item["gatesBeforeSHA256"] == item["gatesAfterSHA256"]) != (item["operation"] == "decline")):
            return False, []
        area = rect(item.get("activityFrame"))
        controls = [rect(item.get(key)) for key in ("primaryFrame", "declineFrame")]
        if area is None or any(control is None for control in controls):
            return False, []
        ax, ay, aw, ah = area
        if any(ax < x + w and x < ax + aw and ay < y + h and y < ay + ah for x, y, w, h in controls):
            return False, []
    navigation = row.get("activityNavigation", [])
    if (not isinstance(navigation, list)
        or [item.get("sourceWorkspace") for item in navigation if isinstance(item, dict)]
            != ["media", "edit", "postproduction", "export"]
        or len(navigation) != 4):
        return False, []
    decision_id = navigation[0].get("decisionBeforeID")
    if not isinstance(decision_id, str) or not decision_id:
        return False, []
    document_window = navigation[0].get("documentWindowNumber")
    navigation_images = []
    for item in navigation:
        if (item.get("destinationWorkspace") != "production" or item.get("phase") != "storyboard"
            or item.get("controlID") != "agent.go-to-decision"
            or item.get("decisionBeforeID") != decision_id or item.get("decisionAfterID") != decision_id
            or not all(item.get(key) is True for key in ("popoverClosed", "approveEnabled", "declineEnabled"))
            or not all(type(item.get(key)) is int for key in
                ("documentWindowNumber", "popoverWindowNumber", "clickWindowNumber"))
            or item["documentWindowNumber"] != document_window
            or item["popoverWindowNumber"] == item["documentWindowNumber"]
            or item["clickWindowNumber"] != item["popoverWindowNumber"]
            or item.get("gatesBeforeSHA256") != decisions[0]["gatesBeforeSHA256"]
            or item.get("gatesAfterSHA256") != item.get("gatesBeforeSHA256")
            or rect(item.get("primaryFrame")) is None or rect(item.get("declineFrame")) is None):
            return False, []
        captures = item.get("screenshots", [])
        if (not isinstance(captures, list) or len(captures) != 2
            or any(not isinstance(name, str) for name in captures)):
            return False, []
        px, py, pw, ph = rect(item["primaryFrame"])
        dx, dy, dw, dh = rect(item["declineFrame"])
        if px < dx + dw and dx < px + pw and py < dy + dh and dy < py + ph:
            return False, []
        navigation_images.extend(captures)
    if len(set(navigation_images)) != 8:
        return False, []
    images = row.get("screenshots", [])
    valid = len(images) == 3 and len(set(images)) == 3 and all(
        isinstance(name, str) and Path(name).name == name and (output / name).is_file()
        and (output / name).read_bytes().startswith(b"\x89PNG\r\n\x1a\n") for name in images
    )
    if not valid or any(name in images for name in navigation_images):
        return False, []
    valid_navigation_images = all(
        isinstance(name, str) and Path(name).name == name and (output / name).is_file()
        and (output / name).read_bytes().startswith(b"\x89PNG\r\n\x1a\n") for name in navigation_images
    )
    return (True, images + navigation_images) if valid_navigation_images else (False, [])


def parse_events(text):
    rows = []
    for line in text.splitlines():
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if isinstance(row, dict) and "event" in row:
            rows.append(row)
    return rows


def production_decisions_evidence(rows, output, scale):
    cases = [row for row in rows if row.get("event") == "production-decisions-owner"]
    if len(cases) != 1:
        return False, []
    row = cases[0]
    folder = output / row["evidenceDirectory"]
    messages = json.loads((folder / "messages.json").read_text())
    later_messages = json.loads((folder / "later-messages.json").read_text())
    external = json.loads((folder / "external-decisions.json").read_text())
    requests = json.loads((folder / "runtime-requests.json").read_text())
    records = [record for message in messages for record in message.get("hostStateRecords", [])]
    later = external["first"]["gate_decisions"]
    changes = external["changes"]["gate_decisions"]
    navigation = ["pipeline.overview.select.brief", "agent.gate.show-phase", "editor.workspace.edit",
                  "production.ai", "agent.go-to-decision", "Treatment review returned from Edit", "agent.gate.approve"]
    route, reviews = [], []
    for interaction in row.get("interactions", []):
        if interaction.get("kind") == "pointer" and interaction.get("id") in navigation:
            route.append(interaction["id"])
        elif interaction.get("kind") == "verified-state" and interaction.get("label") == "Treatment review returned from Edit":
            reviews.append(interaction.get("evidence", {}))
            route.append(interaction["label"])
    if route != navigation or len(reviews) != 1:
        return False, []
    review = reviews[0]
    images = [str(Path(row["evidenceDirectory"]) / name) for name in row.get("screenshots", [])]
    batch_images = [str(Path(row["evidenceDirectory"]) / name) for name in row.get("batch", {}).get("screenshots", [])]
    images += batch_images
    valid = (row["viewport"]["width"] == 960
        and review.get("phase") == "treatment" and bool(review.get("requestID")) and review["requestID"] != row["laterRequestID"]
        and review.get("artifactSHA256") == hashlib.sha256((folder / "treatment-v3.bin").read_bytes()).hexdigest()
        and review.get("lineageSHA256") == hashlib.sha256((folder / "treatment-v3-lineage.json").read_bytes()).hexdigest()
        and all(sha256_string(review.get(key)) for key in ("gatesBeforeSHA256", "artifactSHA256", "lineageSHA256"))
        and review["gatesBeforeSHA256"] == review.get("gatesAfterSHA256")
        and len(row.get("batchItems", [])) == 7 and len(set(row["batchItems"])) == 7 and len(batch_images) == 2
        and len(requests) == 2 and row["note"] in requests[0] and row["chatNote"] in requests[1]
        and sum(record.get("note") == row["chatNote"] and record["state"] == "declined" for record in records) == 1
        and all(row["chatNote"] not in block.get("text", "")
                for message in messages if message.get("role") == "user" and not message.get("hidden")
                for block in message.get("blocks", []) if block.get("kind") == "text")
        and len(later) == 1 and later[0]["request_id"] == row["laterRequestID"] and later[0]["decision"] == "later"
        and len(changes) == 1 and changes[0]["decision"] == "changes_requested" and changes[0]["note"] == row["externalNote"]
        and external["again"]["gate_decisions"] == []
        and not any(message.get("role") == "user" for message in later_messages)
        and any(record["state"] == "declined" and record.get("note") == row["externalNote"] for record in records)
        and [record.get("currentSHA256") for record in records if record["state"] == "approved"
             and record["phase"] == "treatment" and record.get("artifactPath") == "treatment/v3.md"] == [review["artifactSHA256"]]
        and (folder / "treatment-v1.bin").read_bytes() != (folder / "treatment-v2.bin").read_bytes()
        and len(images) >= 4)
    return valid, images


def run_scale(executable, output, scale, scope="all"):
    from workspace_native_case import timeout_for, validate_processes
    from workspace_native_evidence import validate_case
    if scope not in ACCEPTANCE_SCOPES:
        raise ValueError(f"Unknown acceptance scope: {scope}")
    label = str(round(scale * 100))
    log_path = output / f"scale-{label}.log"
    started = time.monotonic()
    case_results = []
    output_chunks = []
    from workspace_native_evidence import validate_case as validate_whole
    from production_section_evidence import validate_section
    # A migrated case runs as its sections, each in its own process.
    runs = [(scenario, section) for scenario in ACCEPTANCE_SCOPES[scope] if scale in case_scales(scenario)
            for section in SECTIONS.get(scenario, (None,))]
    for scenario, section in runs:
        case_started = time.monotonic()
        try:
            # AppKit must not reopen documents left by an earlier acceptance process.
            if scenario == "generationrecovery":
                case_output, code = run_generation_recovery(executable, output, scale)
            elif scenario == "exportrecovery":
                case_output, code = run_export_recovery(executable, output, scale)
            else:
                if scenario == "storyboard":
                    from production_structure_fixture import prepare
                    prepare(output, scale)
                process = subprocess.run(
                    [executable, "-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    env={
                        **os.environ,
                        "NGV_WORKSPACE_UI_ACCEPTANCE": "1",
                        "NGV_WORKSPACE_UI_EVIDENCE": str(output.resolve()),
                        "NGV_WORKSPACE_UI_SCALE": str(scale),
                        "NGV_WORKSPACE_UI_CASE": scenario,
                        "NGV_INSPECTOR_UI_ACCEPTANCE": "1",
                        **({"NGV_WORKSPACE_UI_SECTION": section} if section else {}),
                    },
                    timeout=timeout_for(scenario, section),
                    check=False,
                    text=True,
                )
                case_output = process.stdout
                code = process.returncode
        except subprocess.TimeoutExpired as error:
            case_output = error.stdout or ""
            if isinstance(case_output, bytes):
                case_output = case_output.decode(errors="replace")
            code = 124
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
            case_output = json.dumps({"event": "failed", "case": scenario, "scale": scale, "reason": str(error)})
            code = 1
        output_chunks.append(case_output)
        case_results.append({
            "case": scenario,
            **({"section": section} if section else {}),
            "exitCode": code,
            "elapsedSeconds": time.monotonic() - case_started,
        })
    output_text = "\n".join(output_chunks)
    log_path.write_text(output_text)
    return_code = next((item["exitCode"] for item in case_results if item["exitCode"] != 0), 0)

    rows = []
    for line in output_text.splitlines():
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if isinstance(row, dict) and "event" in row:
            rows.append(row)

    validations = [validate_section(item["case"], item["section"], parse_events(chunk), output, scale) if "section" in item
                   else validate_whole(item["case"], parse_events(chunk), output, scale)
                   for item, chunk in zip(case_results, output_chunks)]
    valid = (return_code == 0 and all(value[0] for value in validations)
             and all(validate_processes(item["case"], parse_events(chunk), scale)
                     for item, chunk in zip(case_results, output_chunks)))
    return {"completed": valid, "elapsedSeconds": time.monotonic() - started, "events": rows,
            "exitCode": return_code, "cases": case_results, "reason": "completed" if valid else "invalid-evidence",
            "scale": scale, "scope": scope, "screenshots": [name for _, images in validations for name in images]}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("output")
    parser.add_argument("--scope", choices=ACCEPTANCE_SCOPES, default="all")
    parser.add_argument("--case", choices=ALL_CASES)
    parser.add_argument("--scale", type=float, choices=SCALES)
    parser.add_argument("--section")
    args = parser.parse_args(argv)
    output = Path(args.output)
    output.mkdir(parents=True, exist_ok=True)
    if args.case is not None:
        if args.scope != "all" or args.scale is None:
            parser.error("--case requires --scale and cannot be combined with --scope")
        if (args.section is None) != (args.case not in SECTIONS) or (args.section and args.section not in SECTIONS[args.case]):
            parser.error("A migrated case runs exactly one of its sections; any other case runs whole")
        from workspace_native_case import run_case
        return run_case(Path(args.executable), output, args.case, args.scale, section=args.section)
    if args.scale is not None or args.section is not None:
        parser.error("--scale and --section require --case")
    if any(output.iterdir()):
        raise ValueError("Each native scope requires a fresh evidence directory")
    if any(name.startswith("NGV_EXAMPLE_") for name in os.environ):
        raise ValueError("Private example inputs cannot enter public native evidence")
    results = [run_scale(args.executable, output, scale, args.scope) for scale in SCALES
               if any(scale in case_scales(name) for name in ACCEPTANCE_SCOPES[args.scope])]
    completed = all(item["completed"] for item in results)
    result = {
        "completed": completed,
        "scope": args.scope,
        "selectedCases": list(ACCEPTANCE_SCOPES[args.scope]),
        "unexecutedCases": [case for case in ALL_CASES if case not in ACCEPTANCE_SCOPES[args.scope]],
        "fullWorkspaceAcceptance": args.scope == "all" and completed,
        "runs": results,
    }
    (output / "result.json").write_text(json.dumps(result, indent=2, sort_keys=True))
    print(json.dumps(result, sort_keys=True))
    return 0 if result["completed"] else 1



def production_phase_states_evidence(rows, output, scale):
    cases = [row for row in rows if row.get("event") == "production-phase-states-owner"]
    if len(cases) != 1:
        return False, []
    row = cases[0]
    folder = output / row["evidenceDirectory"]
    requests = json.loads((folder / "runtime-requests.json").read_text())
    captures = {item["name"]: item for item in row["captures"]}
    expected = {"design-not-started", "design-unreadable", "design-incomplete", "shotlist-not-started"}
    if set(captures) != expected or row["viewport"]["width"] != 960 or row["actualScale"] != scale:
        return False, []
    for name in ("design-not-started", "shotlist-not-started"):
        item = captures[name]
        if (item["header"], item["row"], item["primary"], item["approvePresent"]) != ("Not started", "Not started", "Start", False):
            return False, []
        if item["center"] != item["reason"] or any(word in item["reason"].lower() for word in ("missing", "incomplete")):
            return False, []
    broken, incomplete = captures["design-unreadable"], captures["design-incomplete"]
    if (broken["header"], broken["primary"], broken["approvePresent"]) != ("Failed", "Repair", False):
        return False, []
    if (incomplete["header"], incomplete["primary"], incomplete["approvePresent"]) != ("Incomplete", "Continue", False):
        return False, []
    if "visual references" not in incomplete["reason"] or len(requests) != 4:
        return False, []
    if ("Start the current production_design phase" not in requests[0]
        or "Resolve its missing evidence" in requests[0]
        or "User direction (verbatim):\n" + row["direction"] + "\nEnd of user direction." not in requests[1]
        or "Repair the current production_design phase" not in requests[2]
        or "Start the current shotlist phase" not in requests[3]):
        return False, []
    for phase in ("design", "shotlist"):
        if (folder / (phase + "-gates-before.bin")).read_bytes() != (folder / (phase + "-gates-after.bin")).read_bytes():
            return False, []
    design_clicks = [item.get("id") for item in row["designInput"]["interactions"] if item.get("kind") == "pointer"]
    shotlist_clicks = [item.get("id") for item in row["shotlistInput"]["interactions"] if item.get("kind") == "pointer"]
    if design_clicks != ["production.phase.go-current", "pipeline.overview.dock.continue", "production.direction", "production.note.field", "production.note.send", "pipeline.overview.dock.continue"] or shotlist_clicks != ["pipeline.overview.dock.continue"]:
        return False, []
    images = sorted({str(Path(row["evidenceDirectory"]) / name) for item in captures.values() for name in item["screenshots"]})
    return len(images) == 4, images


if __name__ == "__main__":
    sys.exit(main())
