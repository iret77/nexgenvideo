import copy
import hashlib
import json
from pathlib import Path
import shutil
import tempfile
import unittest

from production_section_evidence import SPECS, validate_section
from workspace_ui_acceptance import valid_v2_gates
from workspace_ui_sections import SECTIONS, VARIANTS


PHASES = ["project_init", "analysis", "brief", "production_design", "treatment", "script", "storyboard",
          "shot_planning", "bible", "shotlist", "sanity", "frames", "render_review", "render"]
TITLES = ["Project", "Analysis", "Project Brief", "Production Design", "Treatment", "Script", "Storyboard",
          "Shot Planning", "References", "Shot List", "Review", "Review", "Render Review", "Review"]
CASES = {variant: case for case, variant in VARIANTS.items()}
LEVEL = 10 ** (-6 / 20)
PNG = b"\x89PNG\r\n\x1a\n" + b"unit-image" * 200


def digest(value):
    return hashlib.sha256(value if isinstance(value, bytes) else value.encode()).hexdigest()


def gate_rows(kind):
    phases = PHASES if kind == "musicvideo" else [phase for phase in PHASES if phase != "analysis"]
    gates = []
    for index, phase in enumerate(phases):
        following = phases[index + 1] if index + 1 < len(phases) else "complete"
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
            "screenshots": [("startup/" if kind == "musicvideo" and phase in ("project_init", "analysis", "brief") else "")
                + phase + suffix + ".png" for suffix in ("-blocked", "-ready", "-approved")]})
    return phases, gates


class Section:
    """The complete records of one section run: its controls, states, approvals and archived files."""

    def __init__(self, output, case, section, scale):
        self.variant, self.section, self.scale = VARIANTS[case], section, scale
        self.workflow = "core" if self.variant == "core" else "musicvideo"
        self.name = f"scale-{round(scale * 100)}-owner-v2-{self.variant}-{section}"
        self.directory = output / self.name
        self.directory.mkdir(parents=True)
        self.interactions, self.screenshots = [], []
        self.native = {"interactions": self.interactions, "screenshots": self.screenshots, "progress": "progress.json"}
        self.phases, gates = gate_rows(self.workflow)
        early = self.phases[:self.phases.index("script")]
        self.gates = [gate for gate in gates if gate["phase"] in (early if section == "startup" else SPECS[self.variant][section][2])]
        self.row = {"event": "production-v2-section", "section": section, "workflow": self.workflow, "variant": self.variant,
                    "scale": scale, "evidenceDirectory": self.name, "phases": self.phases, "executionFixture": "mixed_generated_imported",
                    "viewport": {"width": 960, "height": 640, "textScale": scale}, "nativeGateApprovals": self.gates,
                    "nativeEvidence": self.native}
        getattr(self, section)()
        if section != "startup" or self.workflow == "musicvideo":
            for gate in self.gates:
                if section != "startup" or gate["phase"] in ("production_design", "treatment"):
                    self.pointer("agent.gate.approve"); self.state("native approval " + gate["phase"], gate)
        for image in [image for gate in self.gates for image in gate["screenshots"]]:
            if not (self.directory / image).exists():
                self.write(image, PNG)
        self.image("actual-window.png")
        self.write("progress.json", {**self.native, "failure": None})
        self.rows = [self.row, {"event": "completed", "case": case, "scale": scale}]

    def pointer(self, *identifiers):
        self.interactions.extend({"kind": "pointer", "id": identifier} for identifier in identifiers)

    def state(self, label, evidence):
        self.interactions.append({"kind": "verified-state", "label": label, "evidence": evidence})

    def write(self, name, value):
        path = self.directory / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(value if isinstance(value, bytes) else json.dumps(value).encode())

    def image(self, name):
        self.screenshots.append(name); self.write(name, PNG)

    def startup(self):
        if self.workflow == "core":
            from test_core_startup_owner_evidence import core_startup_fixture
            self.row.update(core_startup_fixture(self.directory, self.scale, self.gates))
            return
        from test_musicvideo_intake_evidence import intake_fixture
        from test_native_new_musicvideo_evidence import new_musicvideo_fixture
        from test_pattern_recommendations_evidence import pattern_fixture
        from test_playback_reanalysis_evidence import fixture as playback_fixture
        startup = intake_fixture(self.directory / "startup")
        startup.update(new_musicvideo_fixture(self.directory / "startup", self.scale, settings_start=True)[0])
        index = self.phases.index("analysis")
        _, analysis = playback_fixture(self.directory / "startup", self.scale, analysis_gate=self.gates[index])
        self.gates[index] = {**analysis[0], "screenshots": ["startup/" + image for image in analysis[0]["screenshots"]]}
        (self.directory / "patterns").mkdir()
        pattern_fixture(self.directory / "patterns")
        self.row.update(startup=startup, patternEvidenceDirectory="patterns")

    def storyboard(self):
        self.pointer("script.scene.apply", "storyboard.edit.apply", "storyboard.undo", "storyboard.redo", "storyboard.native-sketch.confirm")
        self.state("native Script revision", {"before": 1, "after": 2, "title": "Edited scene"})
        self.state("multiple moments with native Undo and Redo", {"momentIDs": ["moment-0", "moment-1"], "addedRevision": 3,
                                                                  "undoneRevision": 4, "redoneRevision": 5})
        self.state("native sketch assignment", {"momentID": "moment-1", "imageSHA256": "1" * 64, "sourceSHA256": "3" * 64})
        from test_production_frames_owner_evidence import auto_sketch_fixture
        auto_sketch_fixture(self.directory, self.interactions)

    def shotplanning(self):
        self.state("native source range", {"shotID": "shot2", "sha256": "3" * 64, "startTicks": 0, "durationTicks": 2400})
        self.state("native Shot Planning Undo and Redo", {"before": 1, "applied": 2, "undone": 3, "redone": 4})
        from test_production_bible_entity_evidence import viewer_return
        self.interactions.append(viewer_return("shot-planning.picture.shot2", "3" * 64))

    def audio(self):
        media = "media-1"
        self.pointer("editor.workspace.media", "media.action.Import")
        self.interactions.append({"kind": "file-panel", "path": "native-effect.wav", "selectedURLVerified": True})
        self.pointer("preview.transport.backward.end.fill", "media.asset." + media, "source.in." + media, "source.out." + media,
                     "source.insert." + media, "editor.workspace.postproduction")
        self.interactions.append({"kind": "text", "field": {"id": "editing.audio.volume", "actual": "-6.0"}})
        self.state("native additional Music Video audio", {"mediaID": media, "trackID": "effect-track", "clipID": "effect-clip",
            "sourceSHA256": "a" * 64, "firstFrame": 12, "endFrame": 36, "startFrame": 0, "volume": LEVEL, "fps": 24})
        self.row["additionalAudio"] = {"path": "bible/refs/native-effect.wav", "sha256": "a" * 64, "mediaID": media,
                                       "trackID": "effect-track", "clipID": "effect-clip"}

    def references(self):
        from test_production_bible_entity_evidence import fixture
        bible = fixture(self.directory)
        self.interactions.extend(bible["interactions"]); self.screenshots.extend(bible["screenshots"])
        if not any(row.get("label") == "actual generated Bible reference" for row in self.interactions):
            self.state("actual generated Bible reference", {})
        if not any(row.get("id") == "generation-batch.approve" for row in self.interactions):
            self.pointer("generation-batch.approve")
        self.state("native shot reference", {"shotID": "shot1", "assetID": "asset1", "sha256": "4" * 64})

    def shotlist(self):
        from test_production_frames_owner_evidence import auto_sketch_fixture
        auto_sketch_fixture(self.directory, self.interactions)
        self.pointer("animatic.play", "storyboard.view")
        self.state("two moments within one shot", {"playingWhenLeaving": True, "stoppedAfterLeaving": True, "playbackDetached": True,
            "stoppedTick": 600, "endTick": 1200, "firstImageSHA256": "1" * 64, "secondImageSHA256": "2" * 64,
            "boardFingerprintBefore": "board1", "boardFingerprintAfter": "board1",
            "timelineSHA256Before": "7" * 64, "timelineSHA256After": "7" * 64})
        self.image("animatic-left-stopped.png")
        if self.workflow == "core":
            from test_production_technical_owner_evidence import technical_fixture
            technical_fixture(self.directory, self.native, conditioning=False)

    def review(self):
        """The stored input review of a generated and an imported shot; its digest and the compiled direction."""
        prompt = "The dancer crosses the empty stage."
        inputs = json.dumps({"snapshot": {"fingerprint": "d" * 64, "shots": [{"shotID": "shot-1", "compiledPrompt": prompt},
                                                                            {"shotID": "shot-2"}]}}).encode()
        self.write("owner-v2-render-review-evidence.json", inputs)
        self.write("owner-v2-render-review.json", {"reviewEvidence": {"sha256": digest(inputs)},
                                                   "shots": [{"shotID": "shot-1"}, {"shotID": "shot-2"}]})
        return digest(inputs), prompt

    def prerender(self):
        reviewed, prompt = self.review()
        self.pointer("render-review.record-native")
        self.state("reference-only Frames contract", {"generatedFrameClaim": False, "requiredFrameRoles": []})
        self.state("complete compiled direction inspected", {"id": "render-review.final-direction.shot-1", "textSHA256": digest(prompt),
                                                             "height": 80, "coveredHeight": 80, "visiblePages": 1})
        self.state("native pre-render inspection", {"fingerprint": "d" * 64, "reviewEvidenceSHA256": reviewed})

    def take(self):
        from test_production_take_repair_evidence import repair_fixture
        _, prompt = self.review()
        take, package = "a" * 64, "9" * 64
        self.pointer("generation-batch.approve", "take.record-pass", "take.save", "take.use", "take.range.play", "take.range.save", "take.range.add")
        self.state("inspected direction bound to submission", {"shotID": "shot-1", "promptSHA256": digest(prompt), "reviewFingerprint": "d" * 64})
        self.state("real HTTP generation approved natively", {"takeID": take, "packageSHA256": package, "outputSHA256": "5" * 64,
                                                             "promptSHA256": digest(prompt), "providerRequests": 2})
        self.state("native whole-take selection", {"takeID": take, "rejectedSelectionBlocked": True,
                                                   "passes": ["identity", "continuity", "timing", "camera", "audio", "style"]})
        self.state("native reviewed range selected and inserted", {"takeID": take, "reviewID": "range1", "selectedRangeIDAfterUndo": "range1"})
        self.state("complete native take playback", {"input": "nativePointer"})
        self.viewed_take_image()
        self.state("native Take Review image remains in its sheet", {"takeID": take, "imageSHA256": "4" * 64})
        self.pointer("take.workspace.select." + take, "take.workspace.references")
        self.viewed_take_image()
        self.state("native take repair stop and rescue", {"providerRequestsBefore": 4, "providerRequestsAfter": 4,
                                                          "spendEventsBefore": 1, "spendEventsAfter": 1, "takeID": take})
        repair_fixture(self.directory, self.native, shot_id="shot-1", output="5" * 64)
        if self.workflow == "musicvideo":
            self.state("actual Music Video visual arc compiled", {"sectionID": "section1", "visualFunction": "Show the planned shapes",
                "changeExplanation": "The cut changes shape", "compiledSHA256": digest(prompt), "providerPromptMatched": True})
        if self.variant == "performance":
            self.state("real performance timing audio uploaded", {"shotID": "shot-1", "nativeBatchApproved": True,
                "audioSHA256": "e" * 64, "byteCount": 768044, "modeID": "offered-mode"})
        self.write("owner-v2-take.json", {"takeID": take, "shotID": "shot-1", "output": {"sha256": "5" * 64}})
        self.write("owner-v2-generation-package.json", {"id": package, "payload": {"prompt": prompt, "references":
            [{"assetID": "picture", "type": "image", "sourceSHA256": "4" * 64, "submittedSHA256": "4" * 64},
             {"assetID": "phrase", "type": "audio", "sourceSHA256": "e" * 64, "submittedSHA256": "e" * 64}]}})
        self.row.update(takeID=take, rangeID="range1")

    def viewed_take_image(self):
        self.state("image viewer real click and return", {"control": "take.reference.open.0", "sourceSHA256": "4" * 64, "scrollRestored": True,
            "fit": {"oneToOne": False, "imageWidthPt": 640, "imageHeightPt": 360, "viewportWidthPt": 640, "viewportHeightPt": 480,
                    "sourcePixelWidth": 320, "sourcePixelHeight": 180}})

    def alignment(self):
        from test_production_performance_evidence import fixture
        aligned = fixture(self.directory)
        rows = aligned["nativeEvidence"]["interactions"]
        upload = next(row for row in rows if row.get("label") == "real performance timing audio uploaded")
        rows.remove(upload)
        self.interactions.extend(rows)
        self.row.update(performanceAlignment=aligned["performanceAlignment"],
                        preparedTimingAudio={**upload["evidence"], "nativeBatchApproved": False})

    def film(self):
        from test_export_owner_evidence import film_delivery_fixture
        self.pointer("production.assembly.build", "production.assembly.keep", "production.assembly.rebuild")
        self.state("native-dialog-pointer", {"title": "Cancel"})
        self.pointer("production.assembly.rebuild")
        self.state("native-dialog-pointer", {"title": "Rebuild production cut"})
        self.pointer("sequence.build", "sequence.play", "sequence.pause", "sequence.whole", "sequence.inspect-boundary",
                     "sequence.cut.verdict.120", "sequence.cut.observation.120",
                     "sequence.record", "style.begin", "style.record", "export.start", "export.artwork.frame", "export.artwork.remove",
                     "export.qc.recheck")
        self.interactions.append({"kind": "save-panel", "exactURLVerified": True})
        self.state("native assembly drift keep cancel rebuild", {"keepPreservedTimeline": True, "cancelPreservedTimeline": True,
            "rebuildRestoredPlan": True, "gatesUnchanged": True, "editedOpacity": 0.5, "editedClipID": "clip1", "rebuiltClipIDs": ["clip2", "clip3"]})
        for label in ("native production assembly", "complete native film playback", "native timeline style", "actual exported movie and poster"):
            self.state(label, {})
        movie, poster = b"unit-test-movie" * 200, b"\x89PNG\r\n\x1a\n" + b"unit-poster" * 200
        self.write("owner-v2-film.mp4", movie); self.write("owner-v2-film.poster.png", poster)
        self.write("owner-v2-film-review.json", {"schema": "production-sequence-review/v2", "timeline": {"sha256": "e" * 64},
            "reel": {"sha256": "f" * 64}, "wholePlaybackCompleted": True, "adjacentPairCompleted": True,
            "cutFrames": [120], "findings": [{"scope": "wholePlayback"}, {"scope": "adjacentPair"}]})
        receipt = {"schema": "delivery-attempt/v1", "status": "succeeded", "output_sha256": digest(movie), "output_byte_count": len(movie),
                   "probe_qc": {"passed": True, "audio_channels": 2}, "finished_timeline_sha256": "e" * 64}
        self.write("owner-v2-delivery.json", receipt)
        derived = film_delivery_fixture(self.directory, "owner-v2-film.mp4")
        self.write("owner-v2-delivery.json", receipt)
        self.state("native delivery byte changes rejected", derived["outputChangeRejection"])
        self.row["delivery"] = {"posterSelection": derived["posterSelection"], "outputChangeRejection": derived["outputChangeRejection"],
            "reviewFilmSHA256": "f" * 64, "styleFingerprint": "b" * 64, "outputSHA256": digest(movie), "posterSHA256": digest(poster),
            "styleFindingCount": 1, "reviewedBoundaries": [120], "movie": "owner-v2-film.mp4", "decodedMedia": {"verifiedShots": 2,
                "verifiedFrames": 6, "verifiedAudioClips": 2, "decodedAudioSamples": 384000, "audioCorrelation": 0.999, "audioRMS": 0.12}}
        if self.workflow == "core":
            return
        self.row["additionalAudio"] = {"sha256": "a" * 64, "mediaID": "media-1", "trackID": "effect-track", "clipID": "effect-clip"}
        self.state("original Music Video song occurs once", {"startupTrackID": "song-track", "canonicalTrackID": "song-track",
            "clipID": "song-clip", "sourceSHA256": "b" * 64, "startTicks": 0, "sourceInTicks": 0, "durationTicks": 384000, "activeAudioClipCount": 2,
            "mediaRef": "soundtrack", "durationFrames": 240, "volume": 1})
        self.state("native Music Video audio preserved by assembly", {"clipID": "effect-clip", "trackID": "effect-track",
            "sourceSHA256": "a" * 64, "mediaRef": "media-1", "startFrame": 0, "trimStartFrame": 12, "durationFrames": 24, "volume": LEVEL})
        self.write("owner-v2-assembly.json", {"audio": {"trackID": "song-track", "clipID": "song-clip", "source": {"sha256": "b" * 64},
                                                       "startTicks": 0, "sourceInTicks": 0, "durationTicks": 384000}})
        picture_finishing_fixture(self.directory, self.row)

    def cover(self):
        from test_production_cover_owner_evidence import cover_fixture
        cover = {key: True for key in ("nativeCoverEntry", "nativeFormatSubjectModel", "nativeCoverSpendApproval",
                 "actualCoverDownloadedAndPreviewed", "nativeKeepDecision", "typographyExplicitlyDeclined", "pipelineUnchanged")}
        cover.update(cover_fixture(self.directory, self.native))
        self.row["cover"] = cover

    def reopen(self):
        from test_production_object_context_evidence import object_context_fixture
        shots = ("shot", "shot-2")
        canonical = {"reviews/sequence/current.v2.json": "1" * 64}
        self.row.update(canonicalSHA256=canonical, selection=["take", "range"],
            objectContext=object_context_fixture(self.directory / "object-context", expected_scale=self.scale, shots=shots),
            reopened={"canonicalSHA256": dict(canonical), "approvedPhases": self.phases, "complete": True, "selection": ["take", "range"],
                      "alignedShots": list(shots) if self.variant == "performance" else []})


def picture_finishing_fixture(directory, row):
    native, delivery = row["nativeEvidence"], row["delivery"]
    before = {"tracks": [{"id": "picture-track", "type": "video", "muted": False, "clips": [{"id": "picture-clip", "mediaRef": "source-video",
        "startFrame": 0, "durationFrames": 120, "transform": {"centerX": 0.5, "centerY": 0.5,
        "width": 1, "height": 1, "rotation": 0, "flipHorizontal": False, "flipVertical": False}}]},
        {"id": "song-track", "type": "audio", "muted": False, "clips": [{"id": "song-clip", "mediaRef": "soundtrack", "startFrame": 0,
            "trimStartFrame": 0, "durationFrames": 240, "volume": 1}]},
        {"id": "effect-track", "type": "audio", "muted": False, "clips": [{"id": "effect-clip", "mediaRef": "media-1", "startFrame": 0,
            "trimStartFrame": 12, "durationFrames": 24, "volume": LEVEL}]}]}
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


class SectionEvidenceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.baseline = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.baseline.cleanup)
        cls.baseline_root = Path(cls.baseline.name)
        cls.fixtures = {}

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.case_number = 0

    def fixture(self, variant, section, scale=1.0):
        """(rows, output, evidence directory) of a fresh copy of the valid section."""
        key = (variant, section, scale)
        baseline = self.baseline_root / f"{variant}-{section}-{scale}"
        if key not in self.fixtures:
            self.fixtures[key] = Section(baseline, CASES[variant], section, scale).rows
        self.case_number += 1
        output = Path(self.directory.name) / str(self.case_number)
        shutil.copytree(baseline, output)
        rows = copy.deepcopy(self.fixtures[key])
        return rows, output, output / rows[0]["evidenceDirectory"]

    def valid(self, variant, section, rows, output, scale=1.0):
        """The verdict with a progress file that matches the changed records, so only the change itself can fail it."""
        native = rows[0]["nativeEvidence"]
        if native["interactions"]:
            (output / rows[0]["evidenceDirectory"] / native["progress"]).write_text(json.dumps({**native, "failure": None}))
        return validate_section(CASES[variant], section, rows, output, scale)[0]

    def refused(self, variant, section, change):
        rows, output, directory = self.fixture(variant, section)
        change(rows[0], directory)
        return not self.valid(variant, section, rows, output)

    def assert_refused(self, variant, section, cases):
        for name, change in cases.items():
            with self.subTest(variant=variant, section=section, change=name):
                self.assertTrue(self.refused(variant, section, change))

    @staticmethod
    def state(row, label):
        return next(item["evidence"] for item in row["nativeEvidence"]["interactions"] if item.get("label") == label)

    def recorded(self, label, key, value):
        return lambda row, _: self.state(row, label).__setitem__(key, value)

    @staticmethod
    def edited(name, change):
        def edit(_, directory):
            value = json.loads((directory / name).read_text()); change(value); (directory / name).write_text(json.dumps(value))
        return edit

    def test_every_section_passes_complete_and_fails_without_any_of_its_records(self):
        for case, variant in VARIANTS.items():
            for section in SECTIONS[case]:
                with self.subTest(variant=variant, section=section):
                    rows, output, _ = self.fixture(variant, section)
                    self.assertTrue(self.valid(variant, section, rows, output))
                if section == "startup": continue
                controls, labels, phases = SPECS[variant][section]
                for control in controls:
                    with self.subTest(variant=variant, section=section, missing=control):
                        self.assertTrue(self.refused(variant, section, lambda row, _: row["nativeEvidence"].__setitem__("interactions",
                            [item for item in row["nativeEvidence"]["interactions"] if item.get("id") != control])))
                for label in labels:
                    with self.subTest(variant=variant, section=section, missing=label):
                        self.assertTrue(self.refused(variant, section, lambda row, _: row["nativeEvidence"].__setitem__("interactions",
                            [item for item in row["nativeEvidence"]["interactions"] if item.get("label") != label])))
                for index in range(len(phases)):
                    with self.subTest(variant=variant, section=section, unapproved=phases[index]):
                        self.assertTrue(self.refused(variant, section, lambda row, _: row["nativeGateApprovals"].pop(index)))

    def test_each_long_case_scale_is_judged_by_its_own_records(self):
        for scale in (1.0, 1.5):
            rows, output, _ = self.fixture("core", "prerender", scale)
            self.assertTrue(self.valid("core", "prerender", rows, output, scale))
            self.assertFalse(self.valid("core", "prerender", rows, output, 2.5 - scale))
        rows, output, _ = self.fixture("core", "prerender", 1.25)
        self.assertFalse(self.valid("core", "prerender", rows, output, 1.25))

    def test_the_run_is_the_reported_section_film_and_window(self):
        for key, value in (("executionFixture", "private_song_imported"), ("phases", PHASES[:5] + PHASES[6:]), ("variant", "core"),
                           ("viewport", {"width": 960, "height": 640, "textScale": 1.5}), ("section", "film")):
            with self.subTest(key=key):
                self.assertTrue(self.refused("mixed", "prerender", lambda row, _: row.__setitem__(key, value)))
        rows, output, _ = self.fixture("mixed", "prerender")
        self.assertFalse(self.valid("mixed", "prerender", rows + [{"event": "failed"}], output))

    def test_only_project_setup_may_have_no_recorded_lineage(self):
        for kind in ("core", "musicvideo"):
            gates = gate_rows(kind)[1]
            self.assertTrue(valid_v2_gates(gates, kind))
            for index, gate in enumerate(gates):
                with self.subTest(kind=kind, phase=gate["phase"]):
                    changed = copy.deepcopy(gates)
                    changed[index]["lineageSHA256"] = None
                    self.assertIs(valid_v2_gates(changed, kind), gate["phase"] == "project_init")

    def test_a_music_video_approval_shows_its_phase_and_bound_revision(self):
        self.assert_refused("mixed", "film", {key: (lambda row, _, key=key, value=value: self.state(row, "native approval render").__setitem__(key, value)
                                                    or row["nativeGateApprovals"][-1].__setitem__(key, value))
            for key, value in (("openControlID", "agent.gate.open"), ("openedFromPhase", "brief"), ("approvalState", "needs_revision"),
                               ("approvalSHA256", "x"), ("lineageSHA256", None))})

    def test_a_core_approval_follows_its_own_click(self):
        def reverse(row, _):
            events = row["nativeEvidence"]["interactions"]
            index = next(i for i, event in enumerate(events) if event.get("label") == "native approval shotlist")
            events[index - 1:index + 1] = reversed(events[index - 1:index + 1])
        self.assert_refused("core", "shotlist", {"observed before its click": reverse})

    def test_a_music_video_startup_requires_its_real_intake_analysis_and_patterns(self):
        def analysis(row):
            return next(gate for gate in row["nativeGateApprovals"] if gate["phase"] == "analysis")
        def image(change):
            return lambda row, _: analysis(row)["screenshots"].__setitem__(0, change(analysis(row)["screenshots"][0].removeprefix("startup/")))
        self.assert_refused("mixed", "startup", {
            "scaffold instead of native New": lambda row, _: row["startup"].pop("nativeProjectCreation"),
            "no intake": lambda row, _: row.__setitem__("startup", {"nativeIntakeEvidence": []}),
            "no analysis re-measurement": lambda _, directory: (directory / "startup/playback-reanalysis-result.json").write_text("{}"),
            "another analysis": lambda row, _: analysis(row).__setitem__("artifactSHA256", "f" * 64),
            "image without its folder": image(lambda name: name),
            "image of another folder": image(lambda name: "other/" + name),
            "image outside the folder": image(lambda name: "startup/../" + name),
            "another image": image(lambda name: "startup/other.png"),
            "unrecorded Treatment approval": lambda row, _: row["nativeEvidence"].__setitem__("interactions",
                [item for item in row["nativeEvidence"]["interactions"] if item.get("label") != "native approval treatment"]),
            "no pattern records": lambda row, _: row.__setitem__("patternEvidenceDirectory", None)})

    def test_storyboard_edits_are_published_with_undo_and_redo(self):
        moments = "multiple moments with native Undo and Redo"
        self.assert_refused("mixed", "storyboard", {
            "Script unchanged": self.recorded("native Script revision", "after", 1),
            "Undo not published": self.recorded(moments, "undoneRevision", 3),
            "single moment": self.recorded(moments, "momentIDs", ["moment-1"]),
            "sketch without bytes": self.recorded("native sketch assignment", "imageSHA256", None),
            "Later sent a message": self.recorded("Storyboard approval postponed", "userTurns", 1)})

    def test_shot_planning_keeps_redo_and_whole_source_ranges(self):
        self.assert_refused("core", "shotplanning", {
            "Redo missing": self.recorded("native Shot Planning Undo and Redo", "redone", 2),
            "shot picture not opened": self.recorded("image viewer real click and return", "control", "bible.sheet.prop.owner_prop.front"),
            "shot picture did not return": self.recorded("image viewer real click and return", "scrollRestored", False),
            "range offset": self.recorded("native source range", "startTicks", 10),
            "empty range": self.recorded("native source range", "durationTicks", 0)})

    def test_references_spend_only_their_own_generation(self):
        self.assert_refused("core", "references", {
            "reference without bytes": self.recorded("native shot reference", "sha256", None),
            "unrelated generation": lambda row, _: row["nativeEvidence"]["interactions"].insert(0, {"kind": "pointer", "id": "generation-batch.approve"})})

    def test_the_animatic_stops_and_changes_nothing(self):
        animatic = "two moments within one shot"
        self.assert_refused("mixed", "shotlist", {key: self.recorded(animatic, key, value) for key, value in (
            ("playingWhenLeaving", False), ("stoppedAfterLeaving", False), ("playbackDetached", False), ("stoppedTick", 1200), ("endTick", True),
            ("secondImageSHA256", "1" * 64), ("boardFingerprintAfter", "board2"), ("timelineSHA256After", "8" * 64))})

    def test_the_input_inspection_is_the_stored_review(self):
        inspection, direction = "native pre-render inspection", "complete compiled direction inspected"
        self.assert_refused("core", "prerender", {
            "another fingerprint": self.recorded(inspection, "fingerprint", "9" * 64),
            "another review": self.recorded(inspection, "reviewEvidenceSHA256", "9" * 64),
            "another text": self.recorded(direction, "textSHA256", "9" * 64),
            "another shot": self.recorded(direction, "id", "render-review.final-direction.shot-2"),
            "inputs changed after the review": self.edited("owner-v2-render-review-evidence.json",
                                                           lambda value: value["snapshot"]["shots"][0].__setitem__("compiledPrompt", "Another direction.")),
            "review of other shots": self.edited("owner-v2-render-review.json", lambda value: value["shots"].pop()),
            "no stored review": lambda _, directory: (directory / "owner-v2-render-review.json").unlink()})

    def test_the_input_image_opens_in_the_sheet_and_in_the_workspace(self):
        def last_view(key, value):
            return lambda row, _: [item for item in row["nativeEvidence"]["interactions"]
                                   if item.get("label") == "image viewer real click and return"][-1]["evidence"].__setitem__(key, value)
        def without(*ids):
            return lambda row, _: row["nativeEvidence"].__setitem__("interactions",
                [item for item in row["nativeEvidence"]["interactions"] if item.get("id") not in ids])
        self.assertFalse(self.refused("core", "take", lambda *_: None))
        self.assert_refused("core", "take", {
            "another image in the workspace": last_view("sourceSHA256", "7" * 64),
            "workspace scroll lost": last_view("scrollRestored", False),
            "workspace references not opened": without("take.workspace.references"),
            "take not chosen in the workspace": without("take.workspace.select." + "a" * 64),
            "another image in the sheet": self.recorded("native Take Review image remains in its sheet", "imageSHA256", "7" * 64)})

    def test_later_and_keep_each_leave_their_own_record(self):
        from workspace_ui_acceptance import kept_decision_records
        later = {"state": "declined", "phase": "treatment", "toolName": "approve_gate", "artifactPath": "treatment/v1.md", "currentSHA256": "a" * 64}
        keep = {"state": "declined", "phase": "treatment", "toolName": "rewind", "resetPhases": ["treatment"],
                "note": "Follow the singer. Her return needs a clearer setup."}
        self.assertTrue(kept_decision_records([later, keep], [later], "a" * 64))
        for name, records, first in (("no Later", [keep], []), ("Later lost from the chat", [keep], [later]), ("no Keep", [later], [later]),
                ("Later on other bytes", [dict(later, currentSHA256="b" * 64), keep], [dict(later, currentSHA256="b" * 64)]),
                ("Later as a change request", [dict(later, note="x"), keep], [dict(later, note="x")]),
                ("Keep reopened", [later, dict(keep, state="rewound")], [later]),
                ("Keep loses the refused change", [later, dict(keep, note=None)], [later]), ("Keep names no approval", [later, dict(keep, resetPhases=[])], [later])):
            with self.subTest(name):
                self.assertFalse(kept_decision_records(records, first, "a" * 64))

    def test_the_take_is_the_submission_of_the_reviewed_direction(self):
        inspected, generated, repair = ("inspected direction bound to submission", "real HTTP generation approved natively",
                                        "native take repair stop and rescue")
        def both(row, _):
            self.state(row, inspected)["promptSHA256"] = self.state(row, generated)["promptSHA256"] = "9" * 64
        self.assert_refused("core", "take", {
            "another prompt": both,
            "another review": self.recorded(inspected, "reviewFingerprint", "9" * 64),
            "another shot": self.recorded(inspected, "shotID", "shot-2"),
            "no provider request": self.recorded(generated, "providerRequests", 0),
            "another output": self.recorded(generated, "outputSHA256", "9" * 64),
            "another package": self.recorded(generated, "packageSHA256", "8" * 64),
            "repair of another take": self.recorded(repair, "takeID", "b" * 64),
            "stored take of another shot": self.edited("owner-v2-take.json", lambda value: value.__setitem__("shotID", "shot-2")),
            "submitted text differs": self.edited("owner-v2-generation-package.json",
                                                  lambda value: value["payload"].__setitem__("prompt", "Another direction.")),
            "Undo lost the range": self.recorded("native reviewed range selected and inserted", "selectedRangeIDAfterUndo", None),
            "repair spent": self.recorded(repair, "providerRequestsAfter", 5), "repair logged a spend": self.recorded(repair, "spendEventsAfter", 2),
            "generation allowed": self.recorded(repair, "actualGenerationGuardBlocked", False),
            "stale continuation": self.recorded(repair, "staleContinuationBlocked", False),
            "rescue equals stop": lambda row, _: self.state(row, repair).__setitem__("rescueSHA256", self.state(row, repair)["stopSHA256"])})
        def repaired(**changes):
            def change(row, directory):
                from test_production_take_repair_evidence import repair_fixture
                native = row["nativeEvidence"]
                begin = next(i for i, item in enumerate(native["interactions"]) if item.get("label") == "native take repair decisions begin")
                native["interactions"] = [item for item in native["interactions"][:begin] if item.get("label") != repair]
                native["screenshots"] = [name for name in native["screenshots"] if "take-repair" not in name]
                repair_fixture(directory, native, **{"shot_id": "shot-1", "output": "5" * 64, **changes})
                self.state(row, repair).update(providerRequestsBefore=4, providerRequestsAfter=4, spendEventsBefore=1, spendEventsAfter=1)
            return change
        self.assertFalse(self.refused("core", "take", repaired()))
        self.assert_refused("core", "take", {"repair of another shot": repaired(shot_id="shot-2"), "repair of another output": repaired(output="6" * 64)})
        self.assert_refused("performance", "take", {
            "a picture carries the audio's bytes": self.edited("owner-v2-generation-package.json",
                                                               lambda value: value["payload"]["references"][1].update(type="image")),
            "other audio submitted": self.edited("owner-v2-generation-package.json",
                                                 lambda value: value["payload"]["references"][1].update(submittedSHA256="6" * 64)),
            "uploaded audio is not in the package": self.edited("owner-v2-generation-package.json",
                                                                lambda value: value["payload"]["references"].pop()),
            "audio not approved": self.recorded("real performance timing audio uploaded", "nativeBatchApproved", False)})

    def test_the_performance_phrase_was_prepared_for_the_generated_shot(self):
        self.assert_refused("performance", "alignment", {
            "another shot": lambda row, _: row["preparedTimingAudio"].__setitem__("shotID", "imported"),
            "no upload": lambda row, _: row.__setitem__("preparedTimingAudio", {})})

    def test_the_assembly_decisions_are_cancelled_then_confirmed(self):
        def titled(*titles):
            def change(row, _):
                events = row["nativeEvidence"]["interactions"]
                dialogs = [item for item in events if item.get("label") == "native-dialog-pointer"]
                for item, title in zip(dialogs, titles): item["evidence"]["title"] = title
                if len(titles) < len(dialogs): events.remove(dialogs[-1])
            return change
        drift = "native assembly drift keep cancel rebuild"
        self.assert_refused("core", "film", {
            "confirmed first": titled("Rebuild production cut", "Cancel"), "never confirmed": titled("Cancel", "Cancel"), "one dialog": titled("Cancel"),
            **{key: self.recorded(drift, key, False) for key in ("keepPreservedTimeline", "cancelPreservedTimeline", "rebuildRestoredPlan", "gatesUnchanged")},
            "one clip rebuilt": self.recorded(drift, "rebuiltClipIDs", ["same", "same"])})

    def test_every_picture_boundary_gets_its_own_verdict_and_observation(self):
        def without(control):
            def change(row, _):
                events = row["nativeEvidence"]["interactions"]
                events[:] = [item for item in events if item.get("id") != control]
            return change
        self.assert_refused("core", "film", {
            "no verdict": without("sequence.cut.verdict.120"), "no observation": without("sequence.cut.observation.120"),
            "another boundary": lambda row, _: row["delivery"].update(reviewedBoundaries=[90])})

    def test_the_film_files_are_bound_to_their_bytes(self):
        attempt, finished = "owner-v2-delivery.json", "owner-v2-finished-evidence.json"
        cases = {name: (lambda _, directory, name=name: (directory / name).write_bytes(b"changed"))
                 for name in ("owner-v2-film.mp4", "owner-v2-film.poster.png", attempt, "owner-v2-film-review.json", finished)}
        for key, value in (("status", "failed"), ("output_byte_count", 1), ("finished_timeline_sha256", "a" * 64), ("probe_qc", {"passed": False})):
            cases[key] = self.edited(attempt, lambda receipt, key=key, value=value: receipt.__setitem__(key, value))
        cases.update({"finished schema": self.edited(finished, lambda value: value.update(schema="production-finished-evidence/v2")),
                      "finished timeline": self.edited(finished, lambda value: value.update(timelineSHA256="a" * 64)),
                      "older review": self.edited(finished, lambda value: value["review"].update(path="reviews/sequence/current.v1.json")),
                      "review bytes": self.edited(finished, lambda value: value["review"].update(sha256="a" * 64)),
                      "no finish evidence": lambda _, directory: (directory / finished).unlink()})
        self.assert_refused("core", "film", cases)

    def test_the_music_video_film_plays_the_recorded_song_and_effect(self):
        song, effect = "original Music Video song occurs once", "native Music Video audio preserved by assembly"
        def timeline(change):
            """Both picture snapshots changed alike and every digest renewed, so only the audio itself is wrong."""
            def edit(row, directory):
                for key in ("before", "after"):
                    self.edited(f"owner-v2-picture-{key}.json", lambda value: change(value["tracks"]))(row, directory)
                finishing = row["delivery"]["pictureFinishing"]
                for key in ("before", "after"):
                    finishing[key + "SHA256"] = digest((directory / finishing[key]).read_bytes())
                self.state(row, "native Music Video picture before")["timelineSHA256"] = finishing["beforeSHA256"]
                self.state(row, "native Music Video picture finishing").update(finishing)
                self.edited("owner-v2-film-review.json", lambda value: value["timeline"].update(sha256=finishing["afterSHA256"]))(row, directory)
                self.edited("owner-v2-delivery.json", lambda value: value.update(finished_timeline_sha256=finishing["afterSHA256"]))(row, directory)
                from test_export_owner_evidence import finished_evidence_fixture
                finished_evidence_fixture(directory)
            return edit
        self.assertFalse(self.refused("mixed", "film", timeline(lambda tracks: None)))
        self.assert_refused("mixed", "film", {
            "song twice": timeline(lambda tracks: tracks[1]["clips"].append({**tracks[1]["clips"][0], "id": "song-copy"})),
            "song twice under one ID": timeline(lambda tracks: tracks[1]["clips"].append(dict(tracks[1]["clips"][0]))),
            "another song source": timeline(lambda tracks: tracks[1]["clips"][0].__setitem__("mediaRef", "other")),
            "another effect source": timeline(lambda tracks: tracks[2]["clips"][0].__setitem__("mediaRef", "other")),
            "song cut short": timeline(lambda tracks: tracks[1]["clips"][0].__setitem__("durationFrames", 120)),
            "song level changed": timeline(lambda tracks: tracks[1]["clips"][0].__setitem__("volume", 0.5)),
            "song muted": timeline(lambda tracks: tracks[1].__setitem__("muted", True)),
            "song moved": timeline(lambda tracks: tracks[1]["clips"][0].__setitem__("startFrame", 1)),
            "effect level lost": timeline(lambda tracks: tracks[2]["clips"][0].__setitem__("volume", 1)),
            "effect on another track": timeline(lambda tracks: tracks[2].__setitem__("id", "other-track")),
            "another song file": self.recorded(song, "sourceSHA256", "9" * 64),
            "another song length": self.recorded(song, "durationTicks", 1),
            "another effect range": lambda row, _: self.state(row, effect).update(trimStartFrame=13, durationFrames=26),
            "assembly names another clip": self.edited("owner-v2-assembly.json", lambda value: value["audio"].__setitem__("clipID", "other"))})

    def test_the_music_video_keeps_its_picture_correction_in_review_and_export(self):
        def unmirrored_review(row, directory):
            before = row["delivery"]["pictureFinishing"]["beforeSHA256"]
            self.edited("owner-v2-film-review.json", lambda value: value["timeline"].update(sha256=before))(row, directory)
            self.edited("owner-v2-delivery.json", lambda value: value.update(finished_timeline_sha256=before))(row, directory)
            from test_export_owner_evidence import finished_evidence_fixture
            finished_evidence_fixture(directory)
        cases = {key: (lambda row, _, key=key, value=value: row["delivery"]["decodedMedia"].__setitem__(key, value))
                 for key, value in (("asymmetricFrames", 0), ("minimumOriginalDifference", 0.005), ("mirroredClipID", "other-clip"))}
        cases["no native flip"] = lambda row, _: row["nativeEvidence"].__setitem__("interactions",
            [item for item in row["nativeEvidence"]["interactions"] if item.get("id") != "inspector.transform.arrow.left.and.right"])
        cases["review of the unmirrored film"] = unmirrored_review
        self.assert_refused("mixed", "film", cases)

    def test_a_cover_completion_is_no_empty_placeholder(self):
        self.assert_refused("mixed", "cover", {"placeholder": lambda row, _: row["nativeEvidence"]["interactions"].insert(0,
            {"kind": "verified-state", "label": "native optional cover completed", "evidence": {}})})

    def test_the_reopened_film_keeps_its_files_phases_selection_and_objects(self):
        def reopened(key, value):
            return lambda row, _: row["reopened"].__setitem__(key, value)
        def selection(*value):
            return lambda row, _: row.update(selection=list(value)) or row["reopened"].update(selection=list(value))
        self.assert_refused("core", "reopen", {
            "canonical bytes": reopened("canonicalSHA256", {"reviews/sequence/current.v2.json": "0" * 64}),
            "phase unapproved": reopened("approvedPhases", PHASES[:-1]), "incomplete": reopened("complete", False),
            "selection lost": reopened("selection", ["take", "other"]),
            "selection of another take": selection("other", "range"), "selection of another range": selection("take", "other"),
            "no object navigation": lambda row, _: row.__setitem__("objectContext", [])})
        self.assert_refused("performance", "reopen", {
            "aligned shots of another film": reopened("alignedShots", ["shot", "other"]), "one aligned shot": reopened("alignedShots", ["shot"])})

    def test_no_evidence_path_leaves_the_section_directory(self):
        for value in ("../other.png", "/tmp/other.png"):
            with self.subTest(value=value):
                self.assertTrue(self.refused("core", "prerender", lambda row, _: row["nativeEvidence"].__setitem__("screenshots", [value])))


if __name__ == "__main__":
    unittest.main()
