"""Evidence of one section of a migrated owner flow: its own native controls, states, approvals and files."""
import hashlib
import json
from pathlib import Path

import workspace_ui_acceptance as checks

# Per section: the native controls it must press, the verified states it must record and the phases it approves natively.
CORE_SECTIONS = {
    "startup": ((), (), ()),
    "storyboard": ({"script.scene.apply", "storyboard.edit.apply", "storyboard.undo", "storyboard.redo",
                    "storyboard.native-sketch.confirm", "agent.gate.decline", "production.note.send"},
                   {"native Script revision", "multiple moments with native Undo and Redo", "native sketch assignment",
                    "Storyboard approval postponed", "Storyboard direction after Later"}, ("script", "storyboard")),
    "shotplanning": (set(), {"native source range", "native Shot Planning Undo and Redo"}, ("shot_planning",)),
    "references": (set(), {"native shot reference", "native typed Bible entities and source traversal"}, ("bible",)),
    "shotlist": ({"animatic.play", "storyboard.view"}, {"two moments within one shot"}, ("shotlist",)),
    "prerender": ({"render-review.record-native"}, {"reference-only Frames contract", "native pre-render inspection",
                   "complete compiled direction inspected"}, ("sanity", "frames", "render_review")),
    "take": ({"generation-batch.approve", "take.record-pass", "take.save", "take.use", "take.range.play", "take.range.save",
              "take.range.add", "take.repair.save", "take.repair.continue"},
             {"inspected direction bound to submission", "real HTTP generation approved natively", "native take repair stop and rescue",
              "native whole-take selection", "native reviewed range selected and inserted", "complete native take playback"}, ()),
    "film": ({"production.assembly.keep", "production.assembly.rebuild", "production.assembly.build", "sequence.build",
              "sequence.play", "sequence.pause", "sequence.whole", "sequence.inspect-boundary", "sequence.adjacent",
              "sequence.record", "style.begin", "style.record", "export.start", "export.artwork.frame",
              "export.artwork.remove", "export.qc.recheck"},
             {"native assembly drift keep cancel rebuild", "native production assembly", "complete native film playback",
              "native timeline style", "native delivery byte changes rejected", "actual exported movie and poster"}, ("render",)),
    "reopen": (set(), set(), ()),
}


def _gates(rows, phases):
    if not isinstance(rows, list) or [row.get("phase") for row in rows] != list(phases):
        return False
    order = checks.CORE_V2_PHASES
    for row in rows:
        index = order.index(row["phase"])
        next_phase = order[index + 1] if index + 1 < len(order) else "complete"
        if (row.get("nextPhase") != next_phase or row.get("approvedPersisted") is not True or row.get("handoffHidden") is not True
            or row.get("approvalState") != "approved" or not checks.sha256_string(row.get("artifactSHA256"))
            or not checks.sha256_string(row.get("lineageSHA256"))
            or not all(checks.sha256_string(row.get(key)) for key in ("gatesBeforeSHA256", "gatesAfterSHA256"))
            or row["gatesBeforeSHA256"] == row["gatesAfterSHA256"]):
            return False
    return True


def _clicked_gates(interactions, gates):
    """The section's gate list is exactly its recorded approvals, each after its own approve click."""
    records = [(index, item.get("evidence")) for index, item in enumerate(interactions)
               if item.get("kind") == "verified-state" and str(item.get("label", "")).startswith("native approval ")]
    clicks = [index for index, item in enumerate(interactions) if item.get("kind") == "pointer" and item.get("id") == "agent.gate.approve"]
    if [evidence for _, evidence in records] != gates or len(clicks) < len(records):
        return False
    previous = -1
    for index, _ in records:
        if not any(previous < click < index for click in clicks):
            return False
        previous = index
    return True


def _progress(native, directory):
    """The section's progress file ends without failure and holds the same interactions and screenshots."""
    name = native.get("progress")
    path = checks.evidence_file(directory, name) if name else None
    if path is None:
        return False
    progress = json.loads(path.read_text())
    return (progress.get("failure") is None and progress.get("interactions") == native.get("interactions")
            and progress.get("screenshots") == native.get("screenshots"))


def _ints(*values):
    return all(type(value) is int for value in values)


def _planning(section, single, lists, interactions):
    """The planning records of the former whole-chain check, each in the section that makes it."""
    sha = checks.sha256_string
    if section == "storyboard":
        script, moments = single["native Script revision"], single["multiple moments with native Undo and Redo"]
        ids, sketches = moments.get("momentIDs"), lists["native sketch assignment"]
        return (_ints(script.get("before"), script.get("after")) and script["after"] > script["before"]
                and isinstance(script.get("title"), str) and bool(script["title"])
                and isinstance(ids, list) and len(ids) >= 2 and len(set(ids)) == len(ids)
                and _ints(moments.get("addedRevision"), moments.get("undoneRevision"), moments.get("redoneRevision"))
                and moments["addedRevision"] < moments["undoneRevision"] < moments["redoneRevision"]
                and bool(sketches) and len({item.get("momentID") for item in sketches}) == len(sketches)
                and all(sha(item.get("imageSHA256")) and sha(item.get("sourceSHA256")) for item in sketches))
    if section == "shotplanning":
        shot, ranges = single["native Shot Planning Undo and Redo"], lists["native source range"]
        return (_ints(shot.get("before"), shot.get("applied"), shot.get("undone"), shot.get("redone"))
                and shot["before"] < shot["applied"] < shot["undone"] < shot["redone"]
                and bool(ranges) and len({item.get("shotID") for item in ranges}) == len(ranges)
                and all(isinstance(item.get("shotID"), str) and sha(item.get("sha256")) and item.get("startTicks") == 0
                        and type(item.get("durationTicks")) is int and item["durationTicks"] > 0 for item in ranges))
    if section == "references":
        approvals = [item for item in interactions if item.get("kind") == "pointer" and item.get("id") == "generation-batch.approve"]
        return (all(isinstance(item.get("shotID"), str) and isinstance(item.get("assetID"), str) and sha(item.get("sha256"))
                    for item in lists["native shot reference"])
                and len(approvals) == len(lists.get("actual generated Bible reference", [])) == 1)
    if section == "shotlist":
        animatic = single["two moments within one shot"]
        return (all(animatic.get(key) is True for key in ("playingWhenLeaving", "stoppedAfterLeaving", "playbackDetached"))
                and isinstance(animatic.get("boardFingerprintBefore"), str) and bool(animatic["boardFingerprintBefore"])
                and animatic.get("boardFingerprintAfter") == animatic["boardFingerprintBefore"]
                and sha(animatic.get("timelineSHA256Before")) and animatic.get("timelineSHA256After") == animatic["timelineSHA256Before"]
                and sha(animatic.get("firstImageSHA256")) and sha(animatic.get("secondImageSHA256"))
                and animatic["firstImageSHA256"] != animatic["secondImageSHA256"]
                and _ints(animatic.get("stoppedTick"), animatic.get("endTick")) and 0 <= animatic["stoppedTick"] < animatic["endTick"])
    if section == "prerender":
        return all(sha(single["native pre-render inspection"].get(key)) for key in ("fingerprint", "reviewEvidenceSHA256"))
    if section == "take":
        inspected, generated = single["inspected direction bound to submission"], lists["real HTTP generation approved natively"]
        if len(generated) != 1 or inspected.get("promptSHA256") != generated[0].get("promptSHA256"):
            return False
        return all(isinstance(item.get("takeID"), str) and item["takeID"]
                   and all(sha(item.get(key)) for key in ("outputSHA256", "promptSHA256"))
                   and type(item.get("providerRequests")) is int and item["providerRequests"] > 0
                   for item in lists["real HTTP generation approved natively"])
    return True


def _take(states, directory, native):
    from production_take_repair_evidence import validate as validate_repair
    repair, ranged, whole = (states["native take repair stop and rescue"], states["native reviewed range selected and inserted"],
                             states["native whole-take selection"])
    return (validate_repair(native, directory)
            and all(repair.get(key) is True for key in ("invalidLimitBlocked", "staleContinuationBlocked", "actualGenerationGuardBlocked"))
            and all(checks.sha256_string(repair.get(key)) for key in ("stopSHA256", "rescueSHA256", "reviewSHA256"))
            and repair["stopSHA256"] != repair["rescueSHA256"]
            and all(type(repair.get(key)) is int for key in ("providerRequestsBefore", "providerRequestsAfter", "spendEventsBefore", "spendEventsAfter"))
            and repair["providerRequestsBefore"] == repair["providerRequestsAfter"] and repair["spendEventsBefore"] == repair["spendEventsAfter"]
            and bool(ranged.get("reviewID")) and ranged.get("selectedRangeIDAfterUndo") == ranged["reviewID"]
            and whole.get("passes") == ["identity", "continuity", "timing", "camera", "audio", "style"]
            and whole.get("rejectedSelectionBlocked") is True
            and states["complete native take playback"].get("input") == "nativePointer"
            and checks.sha256_string(states["inspected direction bound to submission"].get("promptSHA256"))
            and checks.sha256_string(states["inspected direction bound to submission"].get("reviewFingerprint")))


def _film(states, interactions, directory, delivery):
    from export_owner_evidence import film_delivery_evidence
    decoded = delivery.get("decodedMedia", {})
    rebuild = []
    for index, item in enumerate(interactions):
        if item.get("kind") == "pointer" and item.get("id") == "production.assembly.rebuild":
            dialog = next((row for row in interactions[index + 1:] if row.get("kind") == "verified-state"
                           and row.get("label") == "native-dialog-pointer"), {})
            rebuild.append(dialog.get("evidence", {}).get("title"))
    drift = states["native assembly drift keep cancel rebuild"]
    if (rebuild != ["Cancel", "Rebuild production cut"]
        or not all(drift.get(key) is True for key in ("keepPreservedTimeline", "cancelPreservedTimeline", "rebuildRestoredPlan", "gatesUnchanged"))
        or drift.get("editedOpacity") != 0.5 or not drift.get("editedClipID") or len(set(drift.get("rebuiltClipIDs", []))) < 2
        or states["native delivery byte changes rejected"] != delivery.get("outputChangeRejection")
        or not film_delivery_evidence(directory, delivery)
        or not all(checks.sha256_string(delivery.get(key)) for key in ("reviewFilmSHA256", "styleFingerprint", "outputSHA256", "posterSHA256"))
        or delivery.get("styleFindingCount", 0) < 1 or not delivery.get("reviewedBoundaries")
        or decoded.get("verifiedShots", 0) < 2 or decoded.get("verifiedFrames") != 3 * decoded.get("verifiedShots", 0)
        or decoded.get("verifiedAudioClips", 0) < 1 or decoded.get("decodedAudioSamples", 0) < 48_000
        or decoded.get("audioCorrelation", 0) < 0.98 or decoded.get("audioRMS", 0) <= 0.001
        or not any(item.get("kind") == "save-panel" and item.get("exactURLVerified") is True for item in interactions)):
        return False
    movie, poster = checks.evidence_file(directory, delivery.get("movie")), directory / "owner-v2-film.poster.png"
    if (movie is None or hashlib.sha256(movie.read_bytes()).hexdigest() != delivery["outputSHA256"]
            or not poster.is_file() or hashlib.sha256(poster.read_bytes()).hexdigest() != delivery["posterSHA256"]):
        return False
    attempt = json.loads((directory / "owner-v2-delivery.json").read_text())
    review_path = directory / "owner-v2-film-review.json"
    review = json.loads(review_path.read_text())
    finished = json.loads((directory / "owner-v2-finished-evidence.json").read_text())
    return (attempt.get("schema") == "delivery-attempt/v1" and attempt.get("status") == "succeeded"
            and attempt.get("output_sha256") == delivery["outputSHA256"] and attempt.get("output_byte_count") == movie.stat().st_size
            and attempt.get("probe_qc", {}).get("passed") is True and "sequence_review_sha256" not in attempt
            and finished["schema"] == "production-finished-evidence/v1" and checks.sha256_string(finished["timelineSHA256"])
            and finished["timelineSHA256"] == attempt["finished_timeline_sha256"]
            and finished["review"]["path"] == "reviews/sequence/current.v2.json"
            and finished["review"]["sha256"] == hashlib.sha256(review_path.read_bytes()).hexdigest()
            and attempt.get("finished_timeline_sha256") == review.get("timeline", {}).get("sha256")
            and review.get("schema") == "production-sequence-review/v2"
            and review.get("wholePlaybackCompleted") is True and review.get("adjacentPairCompleted") is True
            and review.get("cutFrames") == delivery["reviewedBoundaries"]
            and review.get("reel", {}).get("sha256") == delivery["reviewFilmSHA256"]
            and len(review.get("findings", [])) == len(delivery["reviewedBoundaries"]) + 1)


def validate_section(case, section, rows, output, scale):
    """(valid, screenshots) of one Core film section run."""
    if case == "planning":
        from planning_section_evidence import validate
        return validate(section, rows, output, scale)
    if case != "corefilmreview" or section not in CORE_SECTIONS or scale not in checks.SCALES:
        return False, []
    candidates = [row for row in rows if row.get("event") == "production-v2-section"]
    complete = [row for row in rows if row.get("event") == "completed" and row.get("case") == case]
    if len(candidates) != 1 or len(complete) != 1 or complete[0].get("scale") != scale or any(row.get("event") == "failed" for row in rows):
        return False, []
    row = candidates[0]
    name = f"scale-{round(scale * 100)}-owner-v2-core-{section}"
    directory = Path(output) / name
    if (row.get("scale") != scale or row.get("section") != section or row.get("workflow") != "core"
            or row.get("evidenceDirectory") != name or row.get("phases") != checks.CORE_V2_PHASES):
        return False, []
    try:
        if section == "startup":
            from core_startup_owner_evidence import validate as validate_core_startup
            images = validate_core_startup(directory, row, scale)
            if not _gates(row.get("nativeGateApprovals"), ("project_init", "brief", "production_design", "treatment")):
                return False, []
            return True, [str(Path(name) / image) for image in images]
        native = row.get("nativeEvidence", {})
        interactions = native.get("interactions", [])
        if (row.get("viewport") != {"width": 960, "height": 640, "textScale": scale}
                or not isinstance(interactions, list) or not all(isinstance(item, dict) for item in interactions)):
            return False, []
        pointers = {item.get("id") for item in interactions if item.get("kind") == "pointer"}
        lists = {}
        for item in interactions:
            if item.get("kind") == "verified-state":
                lists.setdefault(item.get("label"), []).append(item.get("evidence", {}))
        states = {label: values[0] for label, values in lists.items()}
        controls, expected_states, phases = CORE_SECTIONS[section]
        repeatable = {"native sketch assignment", "native source range", "native shot reference", "real HTTP generation approved natively"}
        if (not set(controls) <= pointers or not set(expected_states) <= set(states)
                or any(len(lists[label]) != 1 for label in expected_states if label not in repeatable)
                or row.get("executionFixture") != "mixed_generated_imported"
                or not _gates(row.get("nativeGateApprovals"), phases) or not _clicked_gates(interactions, row.get("nativeGateApprovals"))
                or not _progress(native, directory)
                or not _planning(section, states, lists, interactions)):
            return False, []
        context_images = []
        if section == "storyboard":
            from production_frames_owner_evidence import storyboard_review
            valid = storyboard_review(interactions)
        elif section == "shotplanning":
            valid = True
        elif section == "references":
            from production_bible_entity_evidence import validate as validate_bible_entities
            validate_bible_entities(native, directory)
            valid = all((directory / file).is_file() for file in ("bible-typed-pre-save.yaml", "bible-typed-reopened.json"))
        elif section == "shotlist":
            from production_frames_owner_evidence import validate_auto_sketches
            from production_technical_owner_evidence import validate as validate_technical
            ordered = [item.get("id") for item in interactions if item.get("kind") == "pointer" and item.get("id") in ("animatic.play", "storyboard.view")]
            valid = (validate_auto_sketches(native, directory, storyboard=False)
                     and validate_technical(native, directory) and ordered == ["animatic.play", "storyboard.view"]
                     and any(image.endswith("animatic-left-stopped.png") for image in native.get("screenshots", [])))
        elif section == "prerender":
            frames = states["reference-only Frames contract"]
            valid = frames.get("generatedFrameClaim") is False and frames.get("requiredFrameRoles") == []
        elif section == "take":
            valid = _take(states, directory, native)
        elif section == "film":
            valid = _film(states, interactions, directory, row.get("delivery", {}))
        else:
            from production_object_context_evidence import validate_owner as validate_object_context
            canonical = row.get("canonicalSHA256", {})
            entries = validate_object_context(directory / "object-context", row, expected_scale=scale)
            context_images = [str(Path("object-context") / f"object-context-{int(entry['scale'] * 100)}" / image)
                              for entry in entries for image in entry["screenshots"]]
            valid = (bool(canonical) and all(checks.sha256_string(value) for value in canonical.values())
                     and row.get("reopened", {}).get("canonicalSHA256") == canonical and row["reopened"].get("complete") is True
                     and row["reopened"].get("approvedPhases") == checks.CORE_V2_PHASES
                     and row["reopened"].get("selection") == row.get("selection") and bool(row.get("selection")))
        if not valid:
            return False, []
    except (KeyError, TypeError, ValueError, OSError, AttributeError, ImportError):
        return False, []
    images = native.get("screenshots", []) + [image for gate in row["nativeGateApprovals"] for image in gate.get("screenshots", [])] + context_images
    if len(images) != len(set(images)) or (not images and section not in ("reopen",)):
        return False, []
    for image in images:
        path = checks.evidence_file(directory, image)
        if path is None or path.stat().st_size <= 1000 or not path.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
            return False, []
    return True, [str(Path(name) / image) for image in images]
