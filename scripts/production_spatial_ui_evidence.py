"""Require actual native scene, pose, location-sketch and Clay interaction evidence."""
import argparse
import json
import math
import re
from pathlib import Path
from uuid import UUID


CASES = {
    "nativeSceneUI": ("native scene camera transform undo redo",
        {"spatial.location.create", "spatial.object.add", "spatial.transform.apply", "spatial.undo", "spatial.redo",
         "spatial.camera.apply", "spatial.camera.render", "spatial.camera.return"}, set()),
    "nativePoseUI": ("native complete shot poses",
        {"shot-planning.spatial.cancel", "shot-planning.spatial.confirm", "shot-planning.spatial.discard",
         "shot-planning.spatial.scrubber", "shot-planning.spatial.set", "shot-planning.spatial.remove"}, set()),
    "nativeClayUI": ("native full shot Clay render and inspect",
        {"shot-planning.clay.render", "shot-planning.clay.close", "production.input.video.close"}, set()),
    "nativeBibleUI": ("Bible cancel during actual caller hash",
        {"bible.spatial.render", "bible.spatial.cancel", "bible.spatial.assign", "bible.spatial.inspect",
         "production.image-inspection.close", "bible.spatial.reload"}, {"callerCancelled"}),
    "nativeSpatialStoryboardUI": ("native location sketch assigned",
        {"storyboard.spatial.scene", "storyboard.spatial.camera", "storyboard.spatial.assign", "storyboard.spatial.cancel"}, set()),
}


REQUESTED_VIEWPORT = {"nativeBibleUI"}


def viewport_matches(case, row):
    if row.get("viewport") != [960, 640]:
        return False
    return case not in REQUESTED_VIEWPORT or (row.get("requestedViewport") == [960, 640]
        and row["viewport"] == row["requestedViewport"])


def sha256_text(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None


def text(value):
    return isinstance(value, str) and bool(value.strip())


def matrix(value):
    return (isinstance(value, list) and bool(value)
            and all(type(number) in (int, float) and math.isfinite(number) for number in value))


def scene_observed(state, row):
    return (state.get("invalidRatioApplyEnabled") is False and text(state.get("invalidRatioError"))
            and text(state.get("headBeforeInvalidRatio")) and state.get("headAfterInvalidRatio") == state["headBeforeInvalidRatio"]
            and all(matrix(state.get(key)) for key in ("originalMatrix", "movedMatrix", "undoneMatrix", "redoneMatrix"))
            and state["undoneMatrix"] == state["originalMatrix"] != state["movedMatrix"] == state["redoneMatrix"]
            and text(state.get("headBeforeRender")) and state.get("headAfterRender") == state["headBeforeRender"])


def pose_observed(state, row):
    return (all(sha256_text(state.get(key)) for key in ("draftSHA256Before", "draftSHA256AfterCancel", "draftSHA256Written", "draftSHA256AfterReopen"))
            and state["draftSHA256AfterCancel"] == state["draftSHA256Before"] != state["draftSHA256Written"] == state["draftSHA256AfterReopen"]
            and state.get("pendingControlsEnabled") == [False, False, False]
            and isinstance(state.get("positionBeforePending"), str) and state.get("positionAfterDiscard") == state["positionBeforePending"]
            and state.get("reopenedKeyframes") == state.get("authoringFrames"))


def storyboard_observed(state, row):
    return (sha256_text(state.get("fingerprintBeforeCancel")) and state.get("fingerprintAfterCancel") == state["fingerprintBeforeCancel"]
            and sha256_text(state.get("fingerprintAfterAssign")) and state["fingerprintAfterAssign"] != state["fingerprintBeforeCancel"])


def bible_observed(state, row):
    percent = int(row["scale"] * 100)
    selections = row.get("cameraSelections")
    if (not isinstance(selections, list) or not all(isinstance(value, dict) for value in selections)
        or [value.get("view") for value in selections] != [f"{name}_{percent}" for name in ("interrupted", "cancel", "native", "stale", "recovered")]
        or not text(selections[0].get("sceneID")) or not text(selections[0].get("cameraID"))
        or any(value.get("sceneID") != selections[0]["sceneID"] or value.get("cameraID") != selections[0]["cameraID"]
               or value.get("renderEnabledWithoutPurpose") is not False or value.get("renderEnabledWithPurpose") is not True
               for value in selections)):
        return False
    cancels = [row.get(key) for key in ("bibleSHA256BeforeCancel", "bibleSHA256AfterLoadingClose", "bibleSHA256AfterHashCancel", "bibleSHA256AfterPreparedCancel")]
    return (row.get("viewID") == f"native_{percent}" and row.get("recoveredViewID") == f"recovered_{percent}"
            and sha256_text(row.get("previewSHA256")) and row.get("imageSHA256") == row["previewSHA256"] and row.get("imageDecoded") is True
            and sha256_text(row.get("recoveredImageSHA256")) and row.get("recoveredAssignedSHA256") == row["recoveredImageSHA256"]
            and all(sha256_text(value) for value in cancels) and len(set(cancels)) == 1
            and sha256_text(row.get("bibleSHA256BeforeStale")) and sha256_text(row.get("bibleSHA256StaleTarget"))
            and row["bibleSHA256StaleTarget"] != row["bibleSHA256BeforeStale"]
            and row.get("bibleSHA256AfterStaleAssign") == row["bibleSHA256StaleTarget"] and text(row.get("staleError")))


OBSERVATIONS = {"nativeSceneUI": scene_observed, "nativePoseUI": pose_observed,
                "nativeSpatialStoryboardUI": storyboard_observed, "nativeBibleUI": bible_observed}

SCOPED_CASES = {"storage-isolation": tuple(case for case in CASES if case != "nativeBibleUI")}

CANCELLATIONS = {
    "nativeClayUI": ("Clay close during loading", "Clay cancel during actual caller hash"),
    "nativeBibleUI": ("Bible close during loading", "Bible cancel during actual caller hash"),
}


def valid_cancellation(state):
    operation = state.get("operation")
    size, hashed = state.get("bytes"), state.get("hashedBytes")
    return (isinstance(operation, str) and UUID(operation).int != 0
            and type(size) is int and type(hashed) is int and size > 65_536
            and 0 < hashed < size and state.get("callerCancelled") is True)


def valid_reload(state, render_key):
    return (isinstance(state.get("reloadOperation"), str) and isinstance(state.get(render_key), str)
            and UUID(state["reloadOperation"]).int != 0 and UUID(state[render_key]).int != 0
            and UUID(state["reloadOperation"]) != UUID(state[render_key])
            and state.get("reloadClose") == "done" and state.get("renderingDuringReload") is False)


def require_cancellations(case, row):
    labels = CANCELLATIONS.get(case, ())
    if not labels: return
    states = []
    for label in labels:
        matches = [item.get("evidence", {}) for item in row["interactions"]
                   if item.get("kind") == "verified-state" and item.get("label") == label]
        if len(matches) != 1: raise ValueError("native spatial cancellation record coverage")
        try: valid = valid_cancellation(matches[0])
        except (ValueError, TypeError, AttributeError): valid = False
        if not valid: raise ValueError("native spatial cancellation caller hash")
        states.append(matches[0])
    if len({state["operation"] for state in states}) != len(states):
        raise ValueError("native spatial cancellation distinct callers")
    if case == "nativeClayUI":
        success = [item.get("evidence", {}) for item in row["interactions"]
                   if item.get("kind") == "verified-state" and item.get("label") == "Clay reload after render"]
        if len(success) != 1: raise ValueError("native Clay reload after render coverage")
        try:
            valid = (valid_reload(states[-1], "operation") and valid_reload(success[0], "renderOperation")
                     and states[-1].get("notice") == "Render cancelled. Clay video unchanged.")
        except (ValueError, TypeError, AttributeError): valid = False
        if not valid: raise ValueError("native Clay reload state")
    prefix = ("spatial-clay-" if case == "nativeClayUI" else "visual-bible-") + str(int(row["scale"] * 100))
    if not any(re.fullmatch(prefix + r"-\d+-cancelled-during-hash\.png", name) for name in row["screenshots"]):
        raise ValueError("native spatial cancellation screenshot")


def validate(report, directory):
    return validate_cases(report, directory, CASES)


def validate_cases(report, directory, cases):
    try:
        for case in cases:
            label, controls, flags = CASES[case]
            rows = report[case]
            if [row.get("scale") for row in rows] != [1, 1.25, 1.5]:
                return False
            for row in rows:
                interactions = row["interactions"]
                states = {item.get("label"): item.get("evidence", {}) for item in interactions if item.get("kind") == "verified-state"}
                pointers = {item.get("id") for item in interactions if item.get("kind") == "pointer"}
                if (not viewport_matches(case, row) or not controls.issubset(pointers) or label not in states
                    or not all(states[label].get(key) is True for key in flags)
                    or not any(item.get("kind") == "visible-group" and item.get("frames") for item in interactions)
                    or (case in OBSERVATIONS and not OBSERVATIONS[case](states[label], row))):
                    return False
                require_cancellations(case, row)
                if case in {"nativeClayUI", "nativeSpatialStoryboardUI"}:
                    backing = row.get("backingScale")
                    if (row.get("effectiveScale") != row["scale"] or isinstance(backing, bool)
                        or not isinstance(backing, (int, float)) or not math.isfinite(backing) or backing <= 0):
                        return False
                if case == "nativePoseUI":
                    state = states[label]
                    count = state["frameCount"]
                    if count < 3 or state["authoringFrames"] != [0, count // 2, count - 1]:
                        return False
                if case == "nativeClayUI":
                    playback = states.get("complete native Clay playback", {})
                    if (states[label].get("durationSeconds", 0) <= 0 or playback.get("input") != "nativePointer"
                        or playback.get("observedSeconds", 0) <= 0):
                        return False
                images = row["screenshots"]
                if not images or len(images) != len(set(images)):
                    return False
                for image in images:
                    path = local_file(directory, image)
                    if path is None or path.stat().st_size <= 1000 or not path.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
                        return False
                progress = local_file(directory, row["progress"])
                if progress is None:
                    return False
                recorded = json.loads(progress.read_text())
                if recorded.get("failure") or recorded.get("interactions") != interactions or recorded.get("screenshots") != images:
                    return False
        return True
    except (KeyError, TypeError, ValueError, OSError, AttributeError):
        return False


def local_file(directory, name):
    if not isinstance(name, str) or Path(name).name != name or name.startswith("."):
        return None
    path = directory / name
    return path if path.is_file() and not path.is_symlink() else None


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("evidence", type=Path)
    parser.add_argument("--scope", choices=tuple(SCOPED_CASES))
    args = parser.parse_args()
    result = json.loads((args.evidence / "result.json").read_text())
    if result.get("scope") != args.scope:
        raise SystemExit("Native spatial UI evidence belongs to another acceptance scope.")
    cases = SCOPED_CASES[args.scope] if args.scope else CASES
    if not validate_cases(result["productionSpatial"], args.evidence, cases):
        raise SystemExit("Native spatial UI evidence is incomplete or inconsistent.")
