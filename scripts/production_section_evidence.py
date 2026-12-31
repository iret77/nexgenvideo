"""Evidence of one section of a migrated owner flow: its own native controls, states, approvals and files."""
import hashlib
import json
from pathlib import Path

import workspace_ui_acceptance as checks
from workspace_ui_sections import SECTIONS, VARIANTS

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
              "native whole-take selection", "native reviewed range selected and inserted", "complete native take playback",
              "native Take Review image remains in its sheet"}, ()),
    "film": ({"production.assembly.keep", "production.assembly.rebuild", "production.assembly.build", "sequence.build",
              "sequence.play", "sequence.pause", "sequence.whole", "sequence.inspect-boundary",
              "sequence.record", "style.begin", "style.record", "export.start", "export.artwork.frame",
              "export.artwork.remove", "export.qc.recheck"},
             {"native assembly drift keep cancel rebuild", "native production assembly", "complete native film playback",
              "native timeline style", "native delivery byte changes rejected", "actual exported movie and poster"}, ("render",)),
    "reopen": (set(), set(), ()),
}


def _with(section, controls=(), states=()):
    base_controls, base_states, phases = CORE_SECTIONS[section]
    return set(base_controls) | set(controls), set(base_states) | set(states), phases


# The Music Video inserts its effect audio, compiles its visual arc, keeps its song once and makes a cover.
MUSICVIDEO_SECTIONS = {
    **CORE_SECTIONS,
    "audio": ({"editor.workspace.media", "editor.workspace.postproduction", "preview.transport.backward.end.fill"},
              {"native additional Music Video audio"}, ()),
    "take": _with("take", states={"actual Music Video visual arc compiled"}),
    "film": _with("film", states={"native Music Video audio preserved by assembly", "original Music Video song occurs once"}),
    "cover": ({"export.cover.start", "agent.dialog.confirm"}, {"native optional cover completed"}, ()),
}
# The performance uploads its timing phrase with the take and aligns it natively.
PERFORMANCE_SECTIONS = {
    **MUSICVIDEO_SECTIONS,
    "take": _with("take", states={"actual Music Video visual arc compiled", "real performance timing audio uploaded"}),
    "alignment": ({"performance.alignment.play", "performance.alignment.observe", "performance.alignment.confirm",
                   "performance.alignment.close"}, {"native multi-shot performance alignment"}, ()),
}
SPECS = {"core": CORE_SECTIONS, "mixed": MUSICVIDEO_SECTIONS, "performance": PERFORMANCE_SECTIONS}


def _gates(rows, phases, workflow):
    return checks.valid_v2_gate_rows(rows, workflow, phases)


def _clicked_gates(interactions, gates, workflow="core"):
    """The section's gate list is exactly its recorded approvals, each after its own approve click. A Music Video approval
    clicks through its native gate driver, whose row itself carries the control, readiness and three screenshots."""
    records = [(index, item.get("evidence")) for index, item in enumerate(interactions)
               if item.get("kind") == "verified-state" and str(item.get("label", "")).startswith("native approval ")]
    if [evidence for _, evidence in records] != gates:
        return False
    if workflow == "musicvideo":
        return True
    clicks = [index for index, item in enumerate(interactions) if item.get("kind") == "pointer" and item.get("id") == "agent.gate.approve"]
    if len(clicks) < len(records):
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


def _stored_review(directory):
    """(fingerprint, digest of its inputs, compiled direction per shot) of the input review this project stored."""
    review = json.loads((directory / "owner-v2-render-review.json").read_text())
    raw = (directory / "owner-v2-render-review-evidence.json").read_bytes()
    reviewed, snapshot = hashlib.sha256(raw).hexdigest(), json.loads(raw)["snapshot"]
    if review["reviewEvidence"]["sha256"] != reviewed or [shot["shotID"] for shot in review["shots"]] != [shot["shotID"] for shot in snapshot["shots"]]:
        raise ValueError("The stored review does not name its archived inputs")
    return snapshot["fingerprint"], reviewed, {shot["shotID"]: hashlib.sha256(shot["compiledPrompt"].encode()).hexdigest()
                                               for shot in snapshot["shots"] if shot.get("compiledPrompt")}


def _prerender(states, lists, directory):
    """The inspected inputs and every read direction are those of the stored review."""
    fingerprint, reviewed, directions = _stored_review(directory)
    inspection = states["native pre-render inspection"]
    read = {str(item.get("id")).removeprefix("render-review.final-direction."): item.get("textSHA256")
            for item in lists["complete compiled direction inspected"]}
    return (inspection.get("fingerprint") == fingerprint and inspection.get("reviewEvidenceSHA256") == reviewed
            and bool(directions) and read == directions)


def _submission(states, lists, directory, upload=None):
    """The submitted direction, its review, output and uploaded timing audio are those of the stored review and take."""
    fingerprint, _, directions = _stored_review(directory)
    inspected, generated = states["inspected direction bound to submission"], lists["real HTTP generation approved natively"][0]
    take = json.loads((directory / "owner-v2-take.json").read_text())
    package = json.loads((directory / "owner-v2-generation-package.json").read_text())
    payload, shot = package["payload"], inspected.get("shotID")
    return (bool(shot) and inspected.get("reviewFingerprint") == fingerprint and inspected.get("promptSHA256") == directions.get(shot)
            and take["shotID"] == shot and take["takeID"] == generated["takeID"] and take["output"]["sha256"] == generated["outputSHA256"]
            and package["id"] == generated.get("packageSHA256")
            and hashlib.sha256(payload["prompt"].encode()).hexdigest() == inspected["promptSHA256"]
            and (upload is None or [item.get("submittedSHA256") for item in payload["references"] if item.get("type") == "audio"]
                 == [upload.get("audioSHA256")]))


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
        from production_bible_entity_evidence import viewer_returns
        shot, ranges = single["native Shot Planning Undo and Redo"], lists["native source range"]
        pictures = {item.get("evidence", {}).get("control") for item in interactions
                    if item.get("kind") == "verified-state" and item.get("label") == "image viewer real click and return"}
        if len(pictures) != 1 or not str(next(iter(pictures))).startswith("shot-planning.picture."):
            return False
        try:
            viewer_returns(interactions, next(iter(pictures)))
        except ValueError:
            return False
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


def _take_images(states, interactions, take_id):
    """The recorded input image opened and returned in the review sheet, then in the take workspace."""
    from production_bible_entity_evidence import viewer_returns
    control, image = "take.reference.open.0", states["native Take Review image remains in its sheet"].get("imageSHA256")
    opened = [index for index, item in enumerate(interactions)
              if item.get("kind") == "pointer" and item.get("id") == "take.workspace.references"]
    if len(opened) != 1 or not checks.sha256_string(image):
        return False
    before, after = interactions[:opened[0]], interactions[opened[0]:]
    selected = [item.get("id") for item in before if item.get("kind") == "pointer"
                and str(item.get("id")).startswith("take.workspace.select.")]
    try:
        return (selected[-1:] == ["take.workspace.select." + take_id] and len(viewer_returns(before, control, image)) == 1
                and len(viewer_returns(after, control, image)) == 1)
    except ValueError:
        return False


def _take(states, directory, native, take_id):
    from production_take_repair_evidence import validate as validate_repair
    repair, ranged, whole = (states["native take repair stop and rescue"], states["native reviewed range selected and inserted"],
                             states["native whole-take selection"])
    take = json.loads((directory / "owner-v2-take.json").read_text())
    return (validate_repair(native, directory, take) and repair.get("takeID") == take_id
            and all(repair.get(key) is True for key in ("invalidLimitBlocked", "staleContinuationBlocked", "actualGenerationGuardBlocked"))
            and all(checks.sha256_string(repair.get(key)) for key in ("stopSHA256", "rescueSHA256", "reviewSHA256"))
            and repair["stopSHA256"] != repair["rescueSHA256"]
            and all(type(repair.get(key)) is int for key in ("providerRequestsBefore", "providerRequestsAfter", "spendEventsBefore", "spendEventsAfter"))
            and repair["providerRequestsBefore"] == repair["providerRequestsAfter"] and repair["spendEventsBefore"] == repair["spendEventsAfter"]
            and bool(ranged.get("reviewID")) and ranged.get("selectedRangeIDAfterUndo") == ranged["reviewID"]
            and whole.get("passes") == ["identity", "continuity", "timing", "camera", "audio", "style"]
            and whole.get("rejectedSelectionBlocked") is True
            and _take_images(states, native["interactions"], take_id)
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
            and attempt.get("probe_qc", {}).get("passed") is True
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


def _aligned(shots):
    """The two shots of the performance phrase, each reopened with its own alignment receipt."""
    return (isinstance(shots, list) and len(shots) == 2 and len(set(shots)) == 2
            and all(isinstance(shot, str) and shot for shot in shots))


def _musicvideo_startup(directory, row, scale, native, interactions):
    """The native new Music Video with its intake, analysis re-measurement, patterns and the approvals up to Script."""
    from musicvideo_intake_evidence import validate as validate_intake
    from native_new_musicvideo_evidence import validate as validate_new_musicvideo
    from pattern_recommendations_evidence import validate as validate_patterns
    from playback_reanalysis_evidence import validate as validate_playback_reanalysis
    gates = row.get("nativeGateApprovals")
    phases = ("project_init", "analysis", "brief", "production_design", "treatment")
    if not _gates(gates, phases, "musicvideo") or row.get("patternEvidenceDirectory") != "patterns":
        return None
    # The startup flow records its own first approvals; the section driver records Production Design and Treatment.
    driven = [gate for gate in gates if gate["phase"] in ("production_design", "treatment")]
    if not _clicked_gates(interactions, driven, "musicvideo") or not _progress(native, directory):
        return None
    images = ["startup/" + image for image in validate_new_musicvideo(directory / "startup", row.get("startup", {}), scale)]
    images += ["startup/" + image for image in validate_intake(directory / "startup", row.get("startup", {}))]
    analysis = [dict(gate) for gate in gates if gate.get("phase") == "analysis"]
    local = []
    for image in analysis[0].get("screenshots", []):
        name = image.removeprefix("startup/") if isinstance(image, str) and image.startswith("startup/") else ""
        if not name or Path(name).name != name or "\\" in name:
            return None
        local.append(name)
    if len(local) != 3:
        return None
    analysis[0]["screenshots"] = local
    images += ["startup/" + image for image in validate_playback_reanalysis(directory / "startup", analysis, scale)]
    validate_patterns(directory / "patterns")
    return images


def _audio_route(interactions, media_id):
    """Import, Mark In, Mark Out, Insert and the typed level, in this order, on the imported effect."""
    route = []
    for item in interactions:
        if item.get("kind") == "pointer" and item.get("id") in ("editor.workspace.media", "media.action.Import",
                "preview.transport.backward.end.fill", "media.asset." + media_id, "source.in." + media_id,
                "source.out." + media_id, "source.insert." + media_id, "editor.workspace.postproduction"):
            route.append(item["id"])
        elif item.get("kind") == "file-panel" and item.get("path") == "native-effect.wav" and item.get("selectedURLVerified") is True:
            route.append("file-panel")
        elif item.get("kind") == "text" and item.get("field", {}).get("id") == "editing.audio.volume":
            route.append("volume " + str(item["field"].get("actual")))
    expected = ["editor.workspace.media", "media.action.Import", "file-panel", "preview.transport.backward.end.fill",
                "media.asset." + media_id, "source.in." + media_id, "source.out." + media_id, "source.insert." + media_id,
                "editor.workspace.postproduction", "volume -6.0"]
    position = 0
    for step in route:
        if position < len(expected) and step == expected[position]:
            position += 1
    return position == len(expected)


def _audio(states, row, interactions=()):
    """The effect audio inserted natively with its marked range and typed level, as the section reports it."""
    audio, inserted = states["native additional Music Video audio"], row.get("additionalAudio", {})
    return (checks.sha256_string(audio.get("sourceSHA256")) and audio["sourceSHA256"] == inserted.get("sha256")
            and all(audio.get(key) == inserted.get(field) and bool(inserted.get(field))
                    for key, field in (("mediaID", "mediaID"), ("trackID", "trackID"), ("clipID", "clipID")))
            and inserted.get("path") == "bible/refs/native-effect.wav"
            and _ints(audio.get("firstFrame"), audio.get("endFrame"), audio.get("startFrame"), audio.get("fps"))
            # Half a second to one and a half seconds of the effect at the film's frame rate.
            and audio["fps"] > 0 and audio["firstFrame"] == audio["fps"] // 2 and audio["endFrame"] == audio["fps"] * 3 // 2
            and audio["startFrame"] == 0
            and isinstance(audio.get("volume"), float) and abs(audio["volume"] - 10 ** (-6 / 20)) < 1e-6)


def _arc(states):
    arc = states["actual Music Video visual arc compiled"]
    return (arc.get("providerPromptMatched") is True and all(arc.get(key) for key in ("sectionID", "visualFunction", "changeExplanation"))
            and checks.sha256_string(arc.get("compiledSHA256"))
            and arc["compiledSHA256"] == states["inspected direction bound to submission"].get("promptSHA256"))


def _upload(states):
    upload = states["real performance timing audio uploaded"]
    return (isinstance(upload.get("shotID"), str) and bool(upload["shotID"]) and upload.get("nativeBatchApproved") is True
            and checks.sha256_string(upload.get("audioSHA256")) and type(upload.get("byteCount")) is int and upload["byteCount"] > 44
            and bool(upload.get("modeID")) and upload["shotID"] == states["inspected direction bound to submission"].get("shotID"))


def _musicvideo_timeline(states, directory):
    """The archived film plays exactly the recorded song and effect, and its assembly names the song's bytes."""
    song, effect = states["original Music Video song occurs once"], states["native Music Video audio preserved by assembly"]
    assembled = json.loads((directory / "owner-v2-assembly.json").read_text())["audio"]
    if (any(assembled[key] != song.get(key) for key in ("clipID", "startTicks", "sourceInTicks", "durationTicks"))
            or assembled["trackID"] != song.get("canonicalTrackID") or assembled["source"]["sha256"] != song.get("sourceSHA256")):
        return False
    for moment in ("before", "after"):
        tracks = json.loads((directory / f"owner-v2-picture-{moment}.json").read_text())["tracks"]
        audible = [(track["id"], clip) for track in tracks if track["type"] == "audio" and not track["muted"] for clip in track["clips"]]
        if sorted(clip["id"] for _, clip in audible) != sorted([song["clipID"], effect["clipID"]]):
            return False
        heard = {clip["id"]: (track, clip) for track, clip in audible}
        (song_track, song_clip), (effect_track, effect_clip) = heard[song["clipID"]], heard[effect["clipID"]]
        # The recorded media IDs are the ones whose files the app hashed.
        if (song_track != song["canonicalTrackID"] or song_clip["startFrame"] != 0 or song_clip["trimStartFrame"] != 0
                or effect_track != effect["trackID"] or song_clip["mediaRef"] == effect_clip["mediaRef"]
                or any(song_clip[key] != song.get(key) for key in ("mediaRef", "durationFrames", "volume"))
                or any(effect_clip[key] != effect.get(key) for key in ("mediaRef", "startFrame", "trimStartFrame", "durationFrames", "volume"))):
            return False
    return True


def _reopened(row, directory, scale, performance):
    """The kept selection and the aligned shots are those of the plan and assembly the reopened project shows."""
    archive = directory / "object-context" / f"object-context-{int(scale * 100)}"
    shots = [shot["id"] for shot in json.loads((archive / "actual-production-plan.json").read_text())["executionPlan"]["shots"]]
    placements = [item for item in json.loads((archive / "actual-assembly.json").read_text())["placements"] if item["shotID"] == shots[0]]
    return (len(placements) == 1 and row["selection"] == [placements[0].get("takeID"), placements[0].get("nativeRange", {}).get("id")]
            and (not performance or row["reopened"]["alignedShots"] == shots))


def _musicvideo_audio(states, row):
    """The song occurs once from film zero, beside exactly the prepared effect with its range and level."""
    song, effect, prepared = (states["original Music Video song occurs once"], states["native Music Video audio preserved by assembly"],
                              row.get("additionalAudio", {}))
    return (bool(song.get("startupTrackID")) and song["startupTrackID"] == song.get("canonicalTrackID") and bool(song.get("clipID"))
            and checks.sha256_string(song.get("sourceSHA256")) and song.get("startTicks") == 0 and song.get("sourceInTicks") == 0
            and type(song.get("durationTicks")) is int and song["durationTicks"] > 0 and song.get("activeAudioClipCount") == 2
            and type(song.get("durationFrames")) is int and song["durationFrames"] > 0 and song.get("volume") == 1
            and bool(prepared.get("clipID")) and effect.get("clipID") == prepared["clipID"] and effect.get("trackID") == prepared.get("trackID")
            and bool(prepared.get("mediaID")) and effect.get("mediaRef") == prepared["mediaID"]
            and checks.sha256_string(effect.get("sourceSHA256")) and effect["sourceSHA256"] == prepared.get("sha256")
            and effect.get("startFrame") == 0 and _ints(effect.get("trimStartFrame"), effect.get("durationFrames"))
            and effect["trimStartFrame"] > 0 and effect["durationFrames"] == 2 * effect["trimStartFrame"]
            and isinstance(effect.get("volume"), float) and abs(effect["volume"] - 10 ** (-6 / 20)) < 1e-6)


def _musicvideo_film(states, native, directory, delivery):
    from production_picture_finishing_evidence import validate as validate_picture_finishing
    review = json.loads((directory / "owner-v2-film-review.json").read_text())
    attempt = json.loads((directory / "owner-v2-delivery.json").read_text())
    validate_picture_finishing(native, directory, delivery, review, attempt)
    return delivery.get("decodedMedia", {}).get("verifiedAudioClips", 0) >= 2


def _cuts_reviewed(pointers, delivery):
    """Every picture boundary got its own verdict and observation, or the whole film its one confirmation."""
    cuts = delivery.get("reviewedBoundaries")
    return (isinstance(cuts, list) and bool(cuts) and _ints(*cuts)
            and ("sequence.adjacent" in pointers
                 or all({f"sequence.cut.verdict.{cut}", f"sequence.cut.observation.{cut}"} <= pointers for cut in cuts)))


def _cover(native, directory, cover, states):
    from production_cover_owner_evidence import validate as validate_cover
    return (validate_cover(native, directory, cover)
            and all(cover.get(key) is True for key in ("nativeCoverEntry", "nativeFormatSubjectModel", "nativeCoverSpendApproval",
                    "actualCoverDownloadedAndPreviewed", "nativeKeepDecision", "typographyExplicitlyDeclined", "pipelineUnchanged"))
            and checks.sha256_string(cover.get("sha256"))
            and states["native optional cover completed"].get("assetID") == cover.get("assetID"))


def validate_section(case, section, rows, output, scale):
    """(valid, screenshots) of one section run of a migrated owner flow."""
    if case == "planning":
        from planning_section_evidence import validate
        return validate(section, rows, output, scale)
    if case not in SECTIONS or section not in SECTIONS[case] or scale not in checks.case_scales(case):
        return False, []
    variant = VARIANTS[case]
    workflow = "core" if variant == "core" else "musicvideo"
    spec = SPECS[variant]
    candidates = [row for row in rows if row.get("event") == "production-v2-section"]
    complete = [row for row in rows if row.get("event") == "completed" and row.get("case") == case]
    if len(candidates) != 1 or len(complete) != 1 or complete[0].get("scale") != scale or any(row.get("event") == "failed" for row in rows):
        return False, []
    row = candidates[0]
    name = f"scale-{round(scale * 100)}-owner-v2-{variant}-{section}"
    directory = Path(output) / name
    phases_expected = checks.CORE_V2_PHASES if workflow == "core" else checks.MUSICVIDEO_V2_PHASES
    if (row.get("scale") != scale or row.get("section") != section or row.get("workflow") != workflow
            or row.get("variant") != variant or row.get("evidenceDirectory") != name or row.get("phases") != phases_expected):
        return False, []
    context_images = []
    try:
        native = row.get("nativeEvidence", {})
        interactions = native.get("interactions", [])
        if section == "startup" and workflow == "core":
            from core_startup_owner_evidence import validate as validate_core_startup
            images = validate_core_startup(directory, row, scale)
            if not _gates(row.get("nativeGateApprovals"), ("project_init", "brief", "production_design", "treatment"), "core"):
                return False, []
            return True, [str(Path(name) / image) for image in images]
        if (row.get("viewport") != {"width": 960, "height": 640, "textScale": scale}
                or not isinstance(interactions, list) or not all(isinstance(item, dict) for item in interactions)):
            return False, []
        if section == "startup":
            context_images = _musicvideo_startup(directory, row, scale, native, interactions)
            if context_images is None:
                return False, []
        else:
            pointers = {item.get("id") for item in interactions if item.get("kind") == "pointer"}
            lists = {}
            for item in interactions:
                if item.get("kind") == "verified-state":
                    lists.setdefault(item.get("label"), []).append(item.get("evidence", {}))
            states = {label: values[0] for label, values in lists.items()}
            controls, expected_states, phases = spec[section]
            repeatable = {"native sketch assignment", "native source range", "native shot reference", "real HTTP generation approved natively"}
            if (not set(controls) <= pointers or not set(expected_states) <= set(states)
                    or any(len(lists[label]) != 1 for label in expected_states if label not in repeatable)
                    or row.get("executionFixture") != "mixed_generated_imported"
                    or not _gates(row.get("nativeGateApprovals"), phases, workflow)
                    or not _clicked_gates(interactions, row.get("nativeGateApprovals"), workflow)
                    or not _progress(native, directory)
                    or not _planning(section, states, lists, interactions)):
                return False, []
            if section == "storyboard":
                from production_frames_owner_evidence import storyboard_review
                valid = storyboard_review(interactions)
            elif section == "shotplanning":
                valid = True
            elif section == "audio":
                valid = _audio(states, row) and _audio_route(interactions, row["additionalAudio"]["mediaID"])
            elif section == "references":
                from production_bible_entity_evidence import validate as validate_bible_entities
                validate_bible_entities(native, directory)
                valid = all((directory / file).is_file() for file in ("bible-typed-pre-save.yaml", "bible-typed-reopened.json"))
            elif section == "shotlist":
                from production_frames_owner_evidence import validate_auto_sketches
                ordered = [item.get("id") for item in interactions if item.get("kind") == "pointer" and item.get("id") in ("animatic.play", "storyboard.view")]
                valid = (validate_auto_sketches(native, directory, storyboard=False) and ordered == ["animatic.play", "storyboard.view"]
                         and any(image.endswith("animatic-left-stopped.png") for image in native.get("screenshots", [])))
                if workflow == "core":
                    from production_technical_owner_evidence import validate as validate_technical
                    valid = valid and validate_technical(native, directory)
            elif section == "prerender":
                frames = states["reference-only Frames contract"]
                compiled = states["complete compiled direction inspected"]
                valid = (frames.get("generatedFrameClaim") is False and frames.get("requiredFrameRoles") == []
                         and checks.sha256_string(compiled.get("textSHA256")) and bool(compiled.get("id"))
                         and isinstance(compiled.get("height"), (int, float)) and compiled["height"] > 0
                         and compiled.get("coveredHeight", 0) >= compiled["height"] - 1
                         and type(compiled.get("visiblePages")) is int and compiled["visiblePages"] >= 1
                         and _prerender(states, lists, directory))
            elif section == "take":
                take_id, range_id = row.get("takeID"), row.get("rangeID")
                valid = (isinstance(take_id, str) and bool(take_id) and isinstance(range_id, str) and bool(range_id)
                         and lists["real HTTP generation approved natively"][0].get("takeID") == take_id
                         and states["native whole-take selection"].get("takeID") == take_id
                         and states["native reviewed range selected and inserted"].get("takeID") == take_id
                         and states["native reviewed range selected and inserted"].get("reviewID") == range_id
                         and _take(states, directory, native, take_id)
                         and _submission(states, lists, directory, states.get("real performance timing audio uploaded"))
                         and (workflow == "core" or _arc(states))
                         and (variant != "performance" or _upload(states)))
            elif section == "alignment":
                from production_performance_evidence import validate as validate_alignment
                valid = validate_alignment(row, directory, checks.evidence_file, checks.sha256_string,
                                           prepared_upload=row.get("preparedTimingAudio"))
            elif section == "film":
                valid = (_cuts_reviewed(pointers, row.get("delivery", {}))
                         and _film(states, interactions, directory, row.get("delivery", {}))
                         and (workflow == "core" or (_musicvideo_film(states, native, directory, row["delivery"])
                                                     and _musicvideo_audio(states, row) and _musicvideo_timeline(states, directory))))
            elif section == "cover":
                valid = _cover(native, directory, row.get("cover", {}), states)
            else:
                from production_object_context_evidence import validate_owner as validate_object_context
                canonical = row.get("canonicalSHA256", {})
                entries = validate_object_context(directory / "object-context", row, expected_scale=scale)
                context_images = [str(Path("object-context") / f"object-context-{int(entry['scale'] * 100)}" / image)
                                  for entry in entries for image in entry["screenshots"]]
                reopened = row.get("reopened", {})
                valid = (bool(canonical) and all(checks.sha256_string(value) for value in canonical.values())
                         and reopened.get("canonicalSHA256") == canonical and reopened.get("complete") is True
                         and reopened.get("approvedPhases") == phases_expected
                         and reopened.get("selection") == row.get("selection") and isinstance(row.get("selection"), list)
                         and len(row["selection"]) == 2 and all(isinstance(value, str) and value for value in row["selection"])
                         and (_aligned(reopened.get("alignedShots")) if variant == "performance" else reopened.get("alignedShots") == [])
                         and _reopened(row, directory, scale, variant == "performance"))
            if not valid:
                return False, []
    except (KeyError, TypeError, ValueError, OSError, AttributeError, ImportError, IndexError):
        return False, []
    images = native.get("screenshots", []) + [image for gate in row["nativeGateApprovals"] for image in gate.get("screenshots", [])] + context_images
    if len(images) != len(set(images)) or (not images and section not in ("reopen",)):
        return False, []
    for image in images:
        path = checks.evidence_file(directory, image)
        if path is None or path.stat().st_size <= 1000 or not path.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
            return False, []
    return True, [str(Path(name) / image) for image in images]
