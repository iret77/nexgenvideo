import copy
import hashlib
import json
from pathlib import Path
import shutil
import tempfile
import unittest

from workspace_ui_acceptance import owner_evidence, valid_v2_gates
from test_production_frames_owner_evidence import auto_sketch_fixture
from test_pattern_recommendations_evidence import pattern_fixture
from test_musicvideo_intake_evidence import intake_fixture
from test_production_object_context_evidence import object_context_fixture
from test_production_bible_entity_evidence import fixture as bible_entity_fixture


PHASES = ["project_init", "analysis", "brief", "production_design", "treatment", "script", "storyboard",
          "shot_planning", "bible", "shotlist", "sanity", "frames", "render_review", "render"]
TITLES = ["Project", "Analysis", "Project Brief", "Production Design", "Treatment", "Script", "Storyboard",
          "Shot Planning", "References", "Shot List", "Review", "Review", "Render Review", "Review"]


def owner_fixture(output, scale=1.0, kind="musicvideo"):
    name = f"scale-{round(scale * 100)}-owner-v2-{kind}"
    directory = output / name
    directory.mkdir(exist_ok=True)
    gates = []
    phases = PHASES if kind == "musicvideo" else [phase for phase in PHASES if phase != "analysis"]
    native_phases = phases
    for index, phase in enumerate(native_phases):
        following = native_phases[index + 1] if index + 1 < len(native_phases) else "complete"
        gates.append({"phase": phase, "nextPhase": following, "approvedPersisted": True, "handoffHidden": True,
            "gatesBeforeSHA256": "b" * 64, "gatesAfterSHA256": "c" * 64,
            "artifactTitle": TITLES[PHASES.index(phase)], "handoffPhase": following, "surface": "production",
            "selectedPhaseAfter": "render" if following == "complete" else following,
            "controlID": "agent.gate.approve", "openControlID": "agent.gate.show-phase",
            "openedFromPhase": "brief" if phase == "project_init" else "project_init",
            "blockedBeforeApproval": True, "readyBeforeClick": True, "blockedReason": "Required artifact is absent",
            "approvalState": "approved", "approvalSHA256": "a" * 64, "lineageSHA256": "e" * 64,
            "artifactSHA256": "a" * 64, "packagedInstructions": following != "complete",
            "handoffInstructionsSHA256": None if following == "complete" else "d" * 64,
            "handoffTurnID": f"00000000-0000-4000-8000-{index:012d}",
            "screenshots": [("startup/" if kind == "musicvideo" and phase in phases[:5] else "")
                + phase + suffix + ".png" for suffix in ("-blocked", "-ready", "-approved")]})
    controls = ["script.scene.apply", "storyboard.edit.apply", "storyboard.undo", "storyboard.redo",
                "storyboard.native-sketch.confirm", "animatic.play", "storyboard.view", "render-review.record-native", "generation-batch.approve",
                "take.record-pass", "take.save", "take.use", "take.range.play", "take.range.save", "take.range.add",
                "production.assembly.keep", "production.assembly.rebuild",
                "production.assembly.build", "sequence.build", "sequence.play", "sequence.pause", "sequence.inspect-boundary",
                "sequence.whole", "sequence.adjacent", "sequence.record", "style.begin", "style.record",
                "export.artwork.frame", "export.artwork.remove", "export.start", "export.qc.recheck",
                "export.cover.start", "agent.dialog.confirm"]
    labels = ["native Script revision", "multiple moments with native Undo and Redo", "native sketch assignment",
              "two moments within one shot", "native source range", "native Shot Planning Undo and Redo", "native shot reference",
              "reference-only Frames contract", "native pre-render inspection", "inspected direction bound to submission", "real HTTP generation approved natively",
              "native take repair stop and rescue", "native assembly drift keep cancel rebuild",
              "native whole-take selection", "native reviewed range selected and inserted", "native production assembly",
              "complete native film playback", "complete native take playback", "complete compiled direction inspected",
              "native timeline style", "native delivery byte changes rejected", "actual exported movie and poster",
              "native additional Music Video audio", "native Music Video audio preserved by assembly",
              "original Music Video song occurs once", "actual Music Video visual arc compiled"]
    states = {label: {} for label in labels}
    states["two moments within one shot"] = {"playingWhenLeaving": True, "stoppedAfterLeaving": True, "playbackDetached": True,
        "stoppedTick": 600, "endTick": 1200, "firstImageSHA256": "1" * 64, "secondImageSHA256": "2" * 64,
        "boardFingerprintBefore": "board1", "boardFingerprintAfter": "board1", "timelineSHA256Before": "7" * 64, "timelineSHA256After": "7" * 64}
    states["native Script revision"] = {"before": 1, "after": 2, "title": "Edited scene"}
    states["multiple moments with native Undo and Redo"] = {"momentIDs": ["moment-0", "moment-1"], "addedRevision": 3, "undoneRevision": 4, "redoneRevision": 5}
    states["native Shot Planning Undo and Redo"] = {"before": 1, "applied": 2, "undone": 3, "redone": 4}
    states["native sketch assignment"] = {"momentID": "m3", "imageSHA256": "1" * 64, "sourceSHA256": "3" * 64}
    states["native source range"] = {"shotID": "shot2", "sha256": "3" * 64, "startTicks": 0, "durationTicks": 2400}
    states["native shot reference"] = {"shotID": "shot1", "assetID": "asset1", "sha256": "4" * 64}
    states["real HTTP generation approved natively"] = {"takeID": "take1", "outputSHA256": "5" * 64, "promptSHA256": "c" * 64, "providerRequests": 2}
    states["reference-only Frames contract"] = {"generatedFrameClaim": False, "requiredFrameRoles": []}
    states["native reviewed range selected and inserted"] = {"reviewID": "range1", "selectedRangeIDAfterUndo": "range1"}
    states["native whole-take selection"] = {"passes": ["identity", "continuity", "timing", "camera", "audio", "style"],
                                            "rejectedSelectionBlocked": True}
    states["actual Music Video visual arc compiled"] = {"sectionID": "section1", "visualFunction": "Show the actual planned shapes",
        "changeExplanation": "The approved cut changes shape", "compiledSHA256": "c" * 64, "providerPromptMatched": True}
    states["complete native take playback"] = {"input": "nativePointer"}
    states["complete compiled direction inspected"] = {"textSHA256": "c" * 64}
    states["native pre-render inspection"] = {"fingerprint": "d" * 64, "reviewEvidenceSHA256": "6" * 64}
    states["inspected direction bound to submission"] = {"promptSHA256": "c" * 64, "reviewFingerprint": "d" * 64}
    states["native take repair stop and rescue"] = {"invalidLimitBlocked": True, "staleContinuationBlocked": True,
        "actualGenerationGuardBlocked": True, "stopSHA256": "a" * 64, "rescueSHA256": "b" * 64, "reviewSHA256": "c" * 64,
        "providerRequestsBefore": 4, "providerRequestsAfter": 4, "spendEventsBefore": 1, "spendEventsAfter": 1}
    states["native assembly drift keep cancel rebuild"] = {"keepPreservedTimeline": True, "cancelPreservedTimeline": True,
        "rebuildRestoredPlan": True, "gatesUnchanged": True, "editedOpacity": 0.5, "editedClipID": "clip1", "rebuiltClipIDs": ["clip2", "clip3"]}
    interactions = [{"kind": "pointer", "id": key} for key in controls]
    rebuild = interactions.index({"kind": "pointer", "id": "production.assembly.rebuild"})
    interactions[rebuild + 1:rebuild + 1] = [
        {"kind": "verified-state", "label": "native-dialog-pointer", "evidence": {"title": "Cancel"}},
        {"kind": "pointer", "id": "production.assembly.rebuild"},
        {"kind": "verified-state", "label": "native-dialog-pointer", "evidence": {"title": "Rebuild production cut"}}]
    interactions += [{"kind": "verified-state", "label": key, "evidence": value} for key, value in states.items()]
    interactions += [{"kind": "save-panel", "exactURLVerified": True}, {"kind": "visible-group", "frames": [[0, 0, 100, 50]]}]
    images = ["actual-window.png", "animatic-left-stopped.png"]
    for image in images + [image for gate in gates for image in gate["screenshots"]]:
        (directory / image).parent.mkdir(parents=True, exist_ok=True)
        (directory / image).write_bytes(b"\x89PNG\r\n\x1a\n" + b"unit-image" * 200)
    movie = b"unit-test-movie" * 200
    poster = b"\x89PNG\r\n\x1a\n" + b"unit-poster" * 200
    (directory / "owner-v2-film.mp4").write_bytes(movie)
    (directory / "owner-v2-film.poster.png").write_bytes(poster)
    review = {"schema": "production-sequence-review/v2", "timeline": {"sha256": "e" * 64},
              "reel": {"sha256": "f" * 64}, "wholePlaybackCompleted": True, "adjacentPairCompleted": True,
              "cutFrames": [120], "findings": [{"scope": "wholePlayback"}, {"scope": "adjacentPair"}]}
    review_bytes = json.dumps(review).encode()
    (directory / "owner-v2-film-review.json").write_bytes(review_bytes)
    receipt = {"schema": "delivery-attempt/v1", "status": "succeeded", "output_sha256": hashlib.sha256(movie).hexdigest(),
               "output_byte_count": len(movie), "probe_qc": {"passed": True, "audio_channels": 2}, "finished_timeline_sha256": "e" * 64}
    (directory / "owner-v2-delivery.json").write_text(json.dumps(receipt))
    from test_export_owner_evidence import film_delivery_fixture
    derived = film_delivery_fixture(directory, "owner-v2-film.mp4")
    (directory / "owner-v2-delivery.json").write_text(json.dumps(receipt))
    states["native delivery byte changes rejected"].update(derived["outputChangeRejection"])
    bible = bible_entity_fixture(directory)
    images.extend(bible["screenshots"])
    sketch_interactions = []
    auto_sketch_fixture(directory, sketch_interactions)
    render_approval = next(index for index, event in enumerate(interactions) if event.get("id") == "generation-batch.approve")
    references = bible["interactions"] + [{"kind": "verified-state", "label": "actual generated Bible reference", "evidence": {}}]
    interactions[render_approval:render_approval] = references + sketch_interactions
    from test_production_take_repair_evidence import repair_fixture
    repair_fixture(directory, {"interactions": interactions, "screenshots": images})
    if kind == "core":
        from test_production_technical_owner_evidence import technical_fixture
        technical_fixture(directory, {"interactions": interactions, "screenshots": images}, conditioning=False)
    startup = intake_fixture(directory / "startup") if kind == "musicvideo" else None
    if kind == "musicvideo":
        from test_native_new_musicvideo_evidence import new_musicvideo_fixture
        startup.update(new_musicvideo_fixture(directory / "startup", scale, settings_start=True)[0])
        from test_playback_reanalysis_evidence import fixture as playback_fixture
        analysis_index = next(index for index, gate in enumerate(gates) if gate["phase"] == "analysis")
        _, current_analysis = playback_fixture(directory / "startup", scale, analysis_gate=gates[analysis_index])
        gates[analysis_index] = {**current_analysis[0],
            "screenshots": ["startup/" + image for image in current_analysis[0]["screenshots"]]}
    if kind == "musicvideo":
        pattern_directory = directory / "patterns"
        pattern_directory.mkdir(exist_ok=True)
        pattern_fixture(pattern_directory)
    if kind == "core":
        from test_core_startup_owner_evidence import core_startup_fixture
        core_startup_fixture(directory, scale, gates[:4])
        for gate in gates[4:]:
            interactions.extend([{"kind": "pointer", "id": "agent.gate.approve"},
                {"kind": "verified-state", "label": "native approval " + gate["phase"], "evidence": gate}])
    (directory / "progress.json").write_text(json.dumps({"interactions": interactions, "screenshots": images, "failure": None}))
    delivery = {"posterSelection": derived["posterSelection"], "outputChangeRejection": derived["outputChangeRejection"]}
    delivery.update({"reviewFilmSHA256": "f" * 64, "styleFingerprint": "b" * 64, "outputSHA256": hashlib.sha256(movie).hexdigest(),
                     "posterSHA256": hashlib.sha256(poster).hexdigest(), "styleFindingCount": 1, "reviewedBoundaries": [120],
                     "movie": "owner-v2-film.mp4", "decodedMedia": {"verifiedShots": 2, "verifiedFrames": 6, "verifiedAudioClips": 2,
                         "decodedAudioSamples": 384000, "audioCorrelation": 0.999, "audioRMS": 0.12}})
    cover = {key: True for key in ("nativeCoverEntry", "nativeFormatSubjectModel", "nativeCoverSpendApproval",
             "actualCoverDownloadedAndPreviewed", "nativeKeepDecision", "typographyExplicitlyDeclined", "pipelineUnchanged")}
    cover["sha256"] = "a" * 64
    if kind == "musicvideo":
        from test_production_cover_owner_evidence import cover_fixture
        cover.update(cover_fixture(directory, {"interactions": interactions, "screenshots": images}))
    (directory / "progress.json").write_text(json.dumps({"interactions": interactions, "screenshots": images, "failure": None}))
    row = {}
    row.update({"coreStartup": "core-enrollment-result.json" if kind == "core" else None, "startup": startup, "event": "production-v2-owner", "workflow": kind, "scale": scale, "evidenceDirectory": name,
                "executionFixture": "mixed_generated_imported", "phases": phases, "patternEvidenceDirectory": "patterns" if kind == "musicvideo" else None, "viewport": {"width": 960, "height": 640, "textScale": scale},
                "nativeGateApprovals": gates, "canonicalSHA256": {"reviews/sequence/current.v2.json": hashlib.sha256(review_bytes).hexdigest()},
                "reopened": {"approvedPhases": phases, "complete": True},
                "delivery": delivery, "cover": cover, "nativeEvidence": {"interactions": interactions, "screenshots": images, "progress": "progress.json"}})
    row["objectContext"] = object_context_fixture(directory / "object-context", expected_scale=scale)
    if kind == "musicvideo":
        picture_finishing_fixture(directory, row)
    row["reopened"]["canonicalSHA256"] = copy.deepcopy(row["canonicalSHA256"])
    return [row, {"event": "completed", "case": "filmreview" if kind == "musicvideo" else "corefilmreview", "scale": scale}]


def picture_finishing_fixture(directory, row):
    native, delivery = row["nativeEvidence"], row["delivery"]
    before = {"tracks": [{"id": "picture-track", "clips": [{"id": "picture-clip", "mediaRef": "source-video",
        "startFrame": 0, "durationFrames": 120, "transform": {"centerX": 0.5, "centerY": 0.5,
        "width": 1, "height": 1, "rotation": 0, "flipHorizontal": False, "flipVertical": False}}]}]}
    after = copy.deepcopy(before)
    after["tracks"][0]["clips"][0]["transform"]["flipHorizontal"] = True
    receipt = {"clipID": "picture-clip", "screenshot": "fixture-musicvideo-picture-finished.png"}
    for key, value in (("before", before), ("after", after)):
        raw = json.dumps(value).encode()
        receipt[key] = "owner-v2-picture-" + key + ".json"
        receipt[key + "SHA256"] = hashlib.sha256(raw).hexdigest()
        (directory / receipt[key]).write_bytes(raw)
    review_path = directory / "owner-v2-film-review.json"
    review = json.loads(review_path.read_text())
    review["timeline"]["sha256"] = receipt["afterSHA256"]
    raw_review = json.dumps(review).encode()
    review_path.write_bytes(raw_review)
    review_sha = hashlib.sha256(raw_review).hexdigest()
    row["canonicalSHA256"]["reviews/sequence/current.v2.json"] = review_sha
    attempt_path = directory / "owner-v2-delivery.json"
    attempt = json.loads(attempt_path.read_text())
    attempt["finished_timeline_sha256"] = receipt["afterSHA256"]
    attempt_path.write_text(json.dumps(attempt))
    from test_export_owner_evidence import finished_evidence_fixture
    finished_evidence_fixture(directory)
    delivery["pictureFinishing"] = receipt
    delivery["decodedMedia"].update({"mirroredClipID": "picture-clip", "mirroredFrames": 3,
        "asymmetricFrames": 2, "minimumOriginalDifference": 0.05})
    events = native["interactions"]
    index = next(i for i, event in enumerate(events) if event.get("id") == "sequence.build")
    events[index:index] = [{"kind": "verified-state", "label": "native Music Video picture before",
        "evidence": {"clipID": "picture-clip", "timelineSHA256": receipt["beforeSHA256"]}},
        {"kind": "pointer", "id": "inspector.transform.arrow.left.and.right"},
        {"kind": "verified-state", "label": "native Music Video picture finishing",
         "evidence": {**receipt, "previewDifference": 8, "frame": 24}}]
    native["screenshots"].append(receipt["screenshot"])
    (directory / receipt["screenshot"]).write_bytes(b"\x89PNG\r\n\x1a\n" + b"unit-image" * 200)
    (directory / native["progress"]).write_text(json.dumps({**native, "failure": None}))


class V2OwnerEvidenceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.baseline = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.baseline.cleanup)
        cls.baseline_root = Path(cls.baseline.name)
        cls.fixtures = {}

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.output = Path(self.directory.name)
        self.case_root = self.output
        self.case_number = 0

    def fixture(self, scale=1.0, kind="musicvideo"):
        key = (scale, kind)
        baseline = self.baseline_root / (str(scale) + "-" + kind)
        if key not in self.fixtures:
            baseline.mkdir()
            self.fixtures[key] = owner_fixture(baseline, scale, kind)
        self.case_number += 1
        self.output = self.case_root / str(self.case_number)
        shutil.copytree(baseline, self.output)
        return copy.deepcopy(self.fixtures[key])

    def test_actual_v2_cases_and_core_bootstrap_are_distinguished(self):
        for kind in ("core", "musicvideo"):
            for scale in (1.0, 1.25, 1.5):
                rows = self.fixture(scale, kind)
                self.assertTrue(owner_evidence(rows, self.output, scale, kind)[0], (kind, scale))
                for index in range(len(rows[0]["nativeGateApprovals"])):
                    changed = copy.deepcopy(rows)
                    changed[0]["nativeGateApprovals"].pop(index)
                    self.assertFalse(owner_evidence(changed, self.output, scale, kind)[0])

    def test_musicvideo_approval_requires_the_shown_phase_and_bound_revision(self):
        rows = self.fixture(kind="musicvideo")
        for key, value in (("openControlID", "agent.gate.open"), ("openedFromPhase", "brief"),
                           ("approvalState", "needs_revision"), ("approvalSHA256", "d" * 64), ("lineageSHA256", None)):
            with self.subTest(key=key):
                changed = copy.deepcopy(rows)
                changed[0]["nativeGateApprovals"][-1][key] = value
                self.assertFalse(owner_evidence(changed, self.output, 1.0, "musicvideo")[0])

    def test_only_project_setup_may_have_no_recorded_lineage(self):
        for kind in ("core", "musicvideo"):
            gates = self.fixture(kind=kind)[0]["nativeGateApprovals"]
            self.assertTrue(valid_v2_gates(gates, kind))
            for index, gate in enumerate(gates):
                with self.subTest(kind=kind, phase=gate["phase"]):
                    changed = copy.deepcopy(gates)
                    changed[index]["lineageSHA256"] = None
                    self.assertIs(valid_v2_gates(changed, kind), gate["phase"] == "project_init")

    def test_sketch_approval_cannot_be_preceded_by_an_unrelated_generation(self):
        for kind in ("core", "musicvideo"):
            with self.subTest(kind=kind):
                rows = self.fixture(kind=kind)
                self.assertTrue(owner_evidence(rows, self.output, 1.0, kind)[0])
                native = rows[0]["nativeEvidence"]
                native["interactions"].insert(0, {"kind": "pointer", "id": "generation-batch.approve"})
                directory = self.output / rows[0]["evidenceDirectory"]
                (directory / native["progress"]).write_text(json.dumps({**native, "failure": None}))
                self.assertFalse(owner_evidence(rows, self.output, 1.0, kind)[0])

    def test_cover_completion_cannot_include_an_empty_placeholder(self):
        rows = self.fixture()
        self.assertTrue(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])
        native = rows[0]["nativeEvidence"]
        native["interactions"].insert(0, {"kind": "verified-state", "label": "native optional cover completed", "evidence": {}})
        directory = self.output / rows[0]["evidenceDirectory"]
        (directory / native["progress"]).write_text(json.dumps({**native, "failure": None}))
        self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])

    def test_real_intake_is_required_for_musicvideo_owner_acceptance(self):
        for fault in ("intake", "reanalysis", "current-analysis-gate", "missing-prefix", "foreign-prefix", "traversal", "wrong-image"):
            with self.subTest(fault=fault):
                rows = self.fixture()
                original_gates = copy.deepcopy(rows[0]["nativeGateApprovals"])
                self.assertTrue(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])
                self.assertEqual(rows[0]["nativeGateApprovals"], original_gates)
                if fault == "intake":
                    rows[0]["startup"] = {"nativeIntakeEvidence": []}
                elif fault == "reanalysis":
                    directory = self.output / rows[0]["evidenceDirectory"] / "startup"
                    (directory / "playback-reanalysis-result.json").write_text("{}")
                elif fault == "current-analysis-gate":
                    gate = next(gate for gate in rows[0]["nativeGateApprovals"] if gate["phase"] == "analysis")
                    gate["artifactSHA256"] = "f" * 64
                else:
                    gate = next(gate for gate in rows[0]["nativeGateApprovals"] if gate["phase"] == "analysis")
                    basename = gate["screenshots"][0].removeprefix("startup/")
                    gate["screenshots"][0] = {"missing-prefix": basename, "foreign-prefix": "other/" + basename,
                        "traversal": "startup/../" + basename, "wrong-image": "startup/other.png"}[fault]
                self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])

    def test_programmatic_musicvideo_scaffold_is_not_native_new(self):
        rows = self.fixture()
        rows[0]["startup"].pop("nativeProjectCreation")
        self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])

    def test_object_navigation_cannot_be_omitted_from_owner_acceptance(self):
        rows = self.fixture()
        rows[0]["objectContext"] = []
        self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])

    def test_no_owner_flags_replace_input_playback_or_reading(self):
        rows = self.fixture()
        def action(row):
            return (row.get("kind"), row.get("id"), row.get("label"), row.get("field", {}).get("id"))
        for key in {action(row) for row in rows[0]["nativeEvidence"]["interactions"]}:
            changed = copy.deepcopy(rows)
            changed[0]["nativeEvidence"]["interactions"] = [row for row in changed[0]["nativeEvidence"]["interactions"] if action(row) != key]
            self.assertFalse(owner_evidence(changed, self.output, 1.0, "musicvideo")[0], key)
        for key, value in (("executionFixture", "private_song_imported"), ("phases", PHASES[:5] + PHASES[6:]),
                           ("viewport", {"width": 960, "height": 640, "textScale": 1.5}), ("reopened", None)):
            changed = copy.deepcopy(rows); changed[0][key] = value
            self.assertFalse(owner_evidence(changed, self.output, 1.0, "musicvideo")[0])

    def test_owner_claims_follow_from_their_native_records(self):
        rows = self.fixture()
        self.assertTrue(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])
        def state(row, label):
            return next(item["evidence"] for item in row["nativeEvidence"]["interactions"] if item.get("label") == label)
        def reopened(key, value):
            return lambda row: row["reopened"].__setitem__(key, value)
        def recorded(label, key, value):
            return lambda row: state(row, label).__setitem__(key, value)
        cases = {
            "reopen changed canonical bytes": lambda row: row["reopened"]["canonicalSHA256"].__setitem__("reviews/sequence/current.v2.json", "0" * 64),
            "reopened phase unapproved": reopened("approvedPhases", PHASES[:-1]),
            "reopened film incomplete": reopened("complete", False),
            "Script unchanged": recorded("native Script revision", "after", 1),
            "Storyboard Undo not published": recorded("multiple moments with native Undo and Redo", "undoneRevision", 3),
            "single moment": recorded("multiple moments with native Undo and Redo", "momentIDs", ["m1"]),
            "moment without sketch": recorded("multiple moments with native Undo and Redo", "momentIDs", ["m1", "m3"]),
            "same Animatic image": recorded("two moments within one shot", "secondImageSHA256", "1" * 64),
            "Animatic changed the Storyboard": recorded("two moments within one shot", "boardFingerprintAfter", "board2"),
            "Animatic changed the cut": recorded("two moments within one shot", "timelineSHA256After", "8" * 64),
            "Undo lost the selected range": recorded("native reviewed range selected and inserted", "selectedRangeIDAfterUndo", None),
            "Shot Planning Redo missing": recorded("native Shot Planning Undo and Redo", "redone", 2),
            "source range offset": recorded("native source range", "startTicks", 10),
            "empty source range": recorded("native source range", "durationTicks", 0),
            "no provider request": recorded("real HTTP generation approved natively", "providerRequests", 0),
            "reference without bytes": recorded("native shot reference", "sha256", None),
        }
        for name, mutate in cases.items():
            with self.subTest(name):
                changed = copy.deepcopy(rows)
                mutate(changed[0])
                self.assertFalse(owner_evidence(changed, self.output, 1.0, "musicvideo")[0])

    def test_submission_keeps_the_exact_inspected_direction_and_review(self):
        for key in ("promptSHA256", "reviewFingerprint"):
            rows = self.fixture()
            state = next(item["evidence"] for item in rows[0]["nativeEvidence"]["interactions"]
                         if item.get("label") == "inspected direction bound to submission")
            state[key] = "9" * 64
            self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])

    def test_movie_poster_receipt_and_review_are_bound_to_actual_bytes(self):
        rows = self.fixture()
        self.assertTrue(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])
        for name in ("owner-v2-film.mp4", "owner-v2-film.poster.png", "owner-v2-delivery.json", "owner-v2-film-review.json",
                     "owner-v2-finished-evidence.json"):
            rows = self.fixture()
            (self.output / rows[0]["evidenceDirectory"] / name).write_bytes(b"changed")
            self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])
        for key, value in (("status", "failed"), ("output_byte_count", 1), ("finished_timeline_sha256", "a" * 64),
                           ("probe_qc", {"passed": False})):
            rows = self.fixture()
            path = self.output / rows[0]["evidenceDirectory"] / "owner-v2-delivery.json"
            receipt = json.loads(path.read_text()); receipt[key] = value; path.write_text(json.dumps(receipt))
            self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])
        for mutate in (lambda finished: finished.update(schema="production-finished-evidence/v2"),
                       lambda finished: finished.update(timelineSHA256="a" * 64),
                       lambda finished: finished["review"].update(path="reviews/sequence/current.v1.json"),
                       lambda finished: finished["review"].update(sha256="a" * 64),
                       lambda finished: finished.pop("review")):
            rows = self.fixture()
            path = self.output / rows[0]["evidenceDirectory"] / "owner-v2-finished-evidence.json"
            finished = json.loads(path.read_text()); mutate(finished); path.write_text(json.dumps(finished))
            self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])
        rows = self.fixture()
        (self.output / rows[0]["evidenceDirectory"] / "owner-v2-finished-evidence.json").unlink()
        self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])

    def test_screenshot_and_progress_paths_cannot_escape_the_case_directory(self):
        for value in ("../other.png", "/tmp/other.png"):
            rows = self.fixture()
            rows[0]["nativeEvidence"]["screenshots"] = [value]
            self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])

    def test_repair_and_assembly_decisions_require_actual_negative_evidence(self):
        cases = {"two moments within one shot": [("playingWhenLeaving", False), ("stoppedAfterLeaving", False), ("playbackDetached", False), ("stoppedTick", 1200), ("endTick", True)],
            "native take repair stop and rescue": [("providerRequestsAfter", 5), ("spendEventsAfter", 2),
            ("stopSHA256", "b" * 64), ("actualGenerationGuardBlocked", False), ("staleContinuationBlocked", False)],
            "native assembly drift keep cancel rebuild": [("keepPreservedTimeline", False), ("cancelPreservedTimeline", False),
                ("rebuildRestoredPlan", False), ("gatesUnchanged", False), ("rebuiltClipIDs", ["same", "same"])]}
        for label, changes in cases.items():
            for key, value in changes:
                rows = self.fixture()
                state = next(item["evidence"] for item in rows[0]["nativeEvidence"]["interactions"] if item.get("label") == label)
                state[key] = value
                self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0], (label, key))

    def test_rebuild_requires_a_cancelled_then_confirmed_native_alert(self):
        for titles in (["Rebuild production cut", "Cancel"], ["Cancel", "Cancel"], ["Cancel"]):
            rows = self.fixture()
            interactions = rows[0]["nativeEvidence"]["interactions"]
            dialogs = [row for row in interactions if row.get("label") == "native-dialog-pointer"]
            for row, title in zip(dialogs, titles): row["evidence"]["title"] = title
            if len(titles) < len(dialogs): interactions.remove(dialogs[-1])
            self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0], titles)

    def test_core_late_gate_requires_ordered_retained_native_click(self):
        rows = self.fixture(kind="core")
        directory = self.output / rows[0]["evidenceDirectory"]
        from core_startup_owner_evidence import validate as validate_core
        validate_core(directory, rows[0], 1)
        native = rows[0]["nativeEvidence"]
        index = next(i for i, event in enumerate(native["interactions"]) if event.get("label") == "native approval script")
        native["interactions"][index - 1:index + 1] = list(reversed(native["interactions"][index - 1:index + 1]))
        (directory / native["progress"]).write_text(json.dumps({**native, "failure": None}))
        with self.assertRaisesRegex(ValueError, "Core later approvals"):
            validate_core(directory, rows[0], 1)

    def test_musicvideo_retains_native_picture_correction_in_current_review_and_export(self):
        rows = self.fixture()
        self.assertTrue(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])
        for key, value in (("asymmetricFrames", 0), ("minimumOriginalDifference", 0.005), ("mirroredClipID", "other-clip")):
            changed = copy.deepcopy(rows)
            changed[0]["delivery"]["decodedMedia"][key] = value
            self.assertFalse(owner_evidence(changed, self.output, 1.0, "musicvideo")[0], key)
        changed = copy.deepcopy(rows)
        changed[0]["nativeEvidence"]["interactions"] = [event for event in changed[0]["nativeEvidence"]["interactions"]
            if event.get("id") != "inspector.transform.arrow.left.and.right"]
        self.assertFalse(owner_evidence(changed, self.output, 1.0, "musicvideo")[0])
        directory = self.output / rows[0]["evidenceDirectory"]
        attempt_path = directory / "owner-v2-delivery.json"
        review_path = directory / "owner-v2-film-review.json"
        attempt, review = json.loads(attempt_path.read_text()), json.loads(review_path.read_text())
        before_sha = rows[0]["delivery"]["pictureFinishing"]["beforeSHA256"]
        review["timeline"]["sha256"] = before_sha
        raw_review = json.dumps(review).encode()
        review_path.write_bytes(raw_review)
        review_sha = hashlib.sha256(raw_review).hexdigest()
        attempt["finished_timeline_sha256"] = before_sha
        attempt_path.write_text(json.dumps(attempt))
        from test_export_owner_evidence import finished_evidence_fixture
        finished_evidence_fixture(directory)
        rows[0]["canonicalSHA256"]["reviews/sequence/current.v2.json"] = review_sha
        self.assertFalse(owner_evidence(rows, self.output, 1.0, "musicvideo")[0])
