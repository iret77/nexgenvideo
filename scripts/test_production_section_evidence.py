"""The Music Video and performance parts of the section validator: each check binds what its section recorded."""
import copy
from pathlib import Path
import re
import unittest

import production_section_evidence as sections
from workspace_ui_sections import SECTIONS, VARIANTS


def audio():
    states = {"native additional Music Video audio": {"mediaID": "media-1", "trackID": "track-1", "clipID": "clip-1",
        "sourceSHA256": "a" * 64, "firstFrame": 12, "endFrame": 36, "startFrame": 0, "volume": 10 ** (-6 / 20),
        "fps": 24}}
    row = {"additionalAudio": {"path": "bible/refs/native-effect.wav", "sha256": "a" * 64, "mediaID": "media-1",
                               "trackID": "track-1", "clipID": "clip-1"}}
    return states, row


def take():
    return {"inspected direction bound to submission": {"shotID": "shot-1", "promptSHA256": "c" * 64, "reviewFingerprint": "d" * 64},
            "actual Music Video visual arc compiled": {"sectionID": "section-1", "visualFunction": "Open on the stage",
                "changeExplanation": "The cut moves closer", "compiledSHA256": "c" * 64, "providerPromptMatched": True},
            "real performance timing audio uploaded": {"shotID": "shot-1", "nativeBatchApproved": True, "audioSHA256": "e" * 64,
                "byteCount": 768044, "modeID": "offered-mode"}}


class SectionSpecTests(unittest.TestCase):
    def test_every_section_of_a_case_has_its_controls_states_and_approvals(self):
        # Planning is judged by its own evidence module and its own registration test.
        self.assertEqual(set(SECTIONS) - set(VARIANTS), {"planning"})
        for case, variant in VARIANTS.items():
            spec = sections.SPECS[variant]
            for name in SECTIONS[case]:
                with self.subTest(case=case, section=name):
                    self.assertIn(name, spec)
        approved = [phase for name in SECTIONS["filmreview"] for phase in sections.SPECS["mixed"][name][2]]
        # Startup approves Project Init to Treatment; the sections approve every later phase exactly once.
        self.assertEqual(approved, ["script", "storyboard", "shot_planning", "bible", "shotlist", "sanity", "frames",
                                    "render_review", "render"])

    def test_the_app_runs_the_listed_sections_in_their_order(self):
        source = (Path(__file__).parents[1] / "Sources/NexGenVideo/App/ProductionV2SectionAcceptance.swift").read_text()
        table = source.split("static let sections: [OwnerFlowData.Variant: [Section]] = [", 1)[1].split("\n        ]", 1)[0]
        listed = {variant: tuple(re.findall(r"\.(\w+)", names)) for variant, names in re.findall(r"\.(\w+): \[([^\]]*)\]", table)}
        self.assertEqual(listed, {variant: SECTIONS[case] for case, variant in VARIANTS.items()})

    def test_the_music_video_sections_require_their_own_records(self):
        mixed, performance = sections.SPECS["mixed"], sections.SPECS["performance"]
        self.assertIn("native additional Music Video audio", mixed["audio"][1])
        self.assertIn("actual Music Video visual arc compiled", mixed["take"][1])
        self.assertTrue({"native Music Video audio preserved by assembly", "original Music Video song occurs once"} <= mixed["film"][1])
        self.assertTrue(sections.CORE_SECTIONS["film"][1] < mixed["film"][1])
        self.assertEqual(mixed["cover"][:2], ({"export.cover.start", "agent.dialog.confirm"}, {"native optional cover completed"}))
        self.assertIn("real performance timing audio uploaded", performance["take"][1])
        self.assertNotIn("real performance timing audio uploaded", mixed["take"][1])
        self.assertIn("native multi-shot performance alignment", performance["alignment"][1])
        self.assertNotIn("alignment", mixed)


class MusicvideoRecordTests(unittest.TestCase):
    def test_the_effect_audio_matches_the_reported_insert(self):
        states, row = audio()
        self.assertTrue(sections._audio(states, row))
        for key, value in (("sourceSHA256", "b" * 64), ("clipID", "clip-2"), ("startFrame", 1), ("firstFrame", 0),
                           ("endFrame", 12), ("volume", 1.0), ("fps", 30)):
            with self.subTest(key=key):
                changed = copy.deepcopy(states)
                changed["native additional Music Video audio"][key] = value
                self.assertFalse(sections._audio(changed, row))
        for key, value in (("path", "bible/refs/other.wav"), ("sha256", "b" * 64), ("trackID", "")):
            with self.subTest(reported=key):
                changed = copy.deepcopy(row)
                changed["additionalAudio"][key] = value
                self.assertFalse(sections._audio(states, changed))

    def test_the_effect_follows_the_native_import_range_insert_and_level_route(self):
        media = "media-1"
        route = [{"kind": "pointer", "id": "editor.workspace.media"}, {"kind": "pointer", "id": "media.action.Import"},
                 {"kind": "file-panel", "path": "native-effect.wav", "selectedURLVerified": True},
                 {"kind": "pointer", "id": "preview.transport.backward.end.fill"}, {"kind": "pointer", "id": "media.asset." + media},
                 {"kind": "pointer", "id": "preview.scrubber"}, {"kind": "pointer", "id": "source.in." + media},
                 {"kind": "pointer", "id": "preview.scrubber"}, {"kind": "pointer", "id": "source.out." + media},
                 {"kind": "pointer", "id": "source.insert." + media}, {"kind": "pointer", "id": "editor.workspace.postproduction"},
                 {"kind": "text", "field": {"id": "editing.audio.volume", "actual": "-6.0"}}]
        self.assertTrue(sections._audio_route(route, media))
        self.assertFalse(sections._audio_route(route, "media-2"))
        for index in (1, 2, 6, 9, 11):
            with self.subTest(removed=index):
                self.assertFalse(sections._audio_route(route[:index] + route[index + 1:], media))
        swapped = copy.deepcopy(route)
        swapped[6], swapped[8] = swapped[8], swapped[6]
        self.assertFalse(sections._audio_route(swapped, media))
        changed = copy.deepcopy(route)
        changed[-1]["field"]["actual"] = "-3.0"
        self.assertFalse(sections._audio_route(changed, media))

    def test_the_film_keeps_the_song_once_beside_the_prepared_effect(self):
        _, row = audio()
        states = {"original Music Video song occurs once": {"startupTrackID": "song-track", "canonicalTrackID": "song-track",
                      "clipID": "song-clip", "sourceSHA256": "b" * 64, "startTicks": 0, "sourceInTicks": 0, "durationTicks": 384000,
                      "activeAudioClipCount": 2, "mediaRef": "song", "durationFrames": 192, "volume": 1.0},
                  "native Music Video audio preserved by assembly": {"clipID": "clip-1", "trackID": "track-1", "sourceSHA256": "a" * 64,
                      "mediaRef": "media-1", "startFrame": 0, "trimStartFrame": 12, "durationFrames": 24, "volume": 10 ** (-6 / 20)}}
        self.assertTrue(sections._musicvideo_audio(states, row))
        for label, key, value in (("original Music Video song occurs once", "canonicalTrackID", "other"),
                                  ("original Music Video song occurs once", "activeAudioClipCount", 3),
                                  ("original Music Video song occurs once", "startTicks", 48000),
                                  ("original Music Video song occurs once", "durationFrames", 0),
                                  ("original Music Video song occurs once", "volume", 0.5),
                                  ("native Music Video audio preserved by assembly", "clipID", "clip-2"),
                                  ("native Music Video audio preserved by assembly", "mediaRef", "song"),
                                  ("native Music Video audio preserved by assembly", "durationFrames", 25),
                                  ("native Music Video audio preserved by assembly", "volume", 1.0)):
            with self.subTest(label=label, key=key):
                changed = copy.deepcopy(states)
                changed[label][key] = value
                self.assertFalse(sections._musicvideo_audio(changed, row))

    def test_the_reopened_performance_keeps_two_distinct_aligned_shots(self):
        self.assertTrue(sections._aligned(["shot-a", "shot-b"]))
        for shots in (["shot-a", "shot-a"], ["shot-a"], ["shot-a", ""], "xx", None):
            with self.subTest(shots=shots):
                self.assertFalse(sections._aligned(shots))

    def test_the_visual_arc_is_the_inspected_submitted_direction(self):
        states = take()
        self.assertTrue(sections._arc(states))
        for key, value in (("compiledSHA256", "f" * 64), ("providerPromptMatched", False), ("sectionID", "")):
            with self.subTest(key=key):
                changed = copy.deepcopy(states)
                changed["actual Music Video visual arc compiled"][key] = value
                self.assertFalse(sections._arc(changed))

    def test_the_timing_phrase_was_uploaded_with_the_natively_approved_take(self):
        states = take()
        self.assertTrue(sections._upload(states))
        for key, value in (("nativeBatchApproved", False), ("shotID", "shot-2"), ("byteCount", 44), ("audioSHA256", "x"), ("modeID", "")):
            with self.subTest(key=key):
                changed = copy.deepcopy(states)
                changed["real performance timing audio uploaded"][key] = value
                self.assertFalse(sections._upload(changed))

    def test_a_section_outside_its_case_is_refused(self):
        for case, section in (("performance", "startup"), ("performance", "cover"), ("filmreview", "alignment"),
                              ("corefilmreview", "audio"), ("musicvideo", "film")):
            with self.subTest(case=case, section=section):
                self.assertEqual(sections.validate_section(case, section, [], ".", 1.0), (False, []))


if __name__ == "__main__":
    unittest.main()
