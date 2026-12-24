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
            return True, [str(Path(name) / image) for image in images]
        native = row.get("nativeEvidence", {})
        interactions = native.get("interactions", [])
        if (row.get("viewport") != {"width": 960, "height": 640, "textScale": scale}
                or not isinstance(interactions, list) or not all(isinstance(item, dict) for item in interactions)):
            return False, []
        pointers = {item.get("id") for item in interactions if item.get("kind") == "pointer"}
        states = {item.get("label"): item.get("evidence", {}) for item in interactions if item.get("kind") == "verified-state"}
        controls, expected_states, phases = CORE_SECTIONS[section]
        if not set(controls) <= pointers or not set(expected_states) <= set(states) or not _gates(row.get("nativeGateApprovals"), phases):
            return False, []
        context_images = []
        if section == "storyboard":
            from production_frames_owner_evidence import storyboard_review
            valid = storyboard_review(interactions)
        elif section == "references":
            from production_bible_entity_evidence import validate as validate_bible_entities
            validate_bible_entities(native, directory)
            valid = all((directory / file).is_file() for file in ("bible-typed-pre-save.yaml", "bible-typed-reopened.json"))
        elif section == "shotlist":
            from production_frames_owner_evidence import validate_auto_sketches
            from production_technical_owner_evidence import validate as validate_technical
            animatic = states["two moments within one shot"]
            valid = (validate_auto_sketches(native, directory, storyboard=False, discovery=False)
                     and validate_technical(native, directory)
                     and all(animatic.get(key) is True for key in ("playingWhenLeaving", "stoppedAfterLeaving", "playbackDetached"))
                     and type(animatic.get("stoppedTick")) is int and type(animatic.get("endTick")) is int
                     and 0 <= animatic["stoppedTick"] < animatic["endTick"])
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
                     and row.get("reopened", {}).get("canonicalSHA256") == canonical and row["reopened"].get("complete") is True)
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
