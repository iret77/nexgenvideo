"""The Music Video and performance parts of the section validator: each check binds what its section recorded."""
import copy
import unittest

import production_section_evidence as sections
from workspace_ui_sections import SECTIONS, VARIANTS


def audio():
    states = {"native additional Music Video audio": {"mediaID": "media-1", "trackID": "track-1", "clipID": "clip-1",
        "sourceSHA256": "a" * 64, "firstFrame": 12, "endFrame": 36, "startFrame": 0, "volume": 10 ** (-6 / 20)}}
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
        for case, names in SECTIONS.items():
            spec = sections.SPECS[VARIANTS[case]]
            for name in names:
                with self.subTest(case=case, section=name):
                    self.assertIn(name, spec)
        approved = [phase for name in SECTIONS["filmreview"] for phase in sections.SPECS["mixed"][name][2]]
        # Startup approves Project Init to Treatment; the sections approve every later phase exactly once.
        self.assertEqual(approved, ["script", "storyboard", "shot_planning", "bible", "shotlist", "sanity", "frames",
                                    "render_review", "render"])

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
                           ("endFrame", 12), ("volume", 1.0)):
            with self.subTest(key=key):
                changed = copy.deepcopy(states)
                changed["native additional Music Video audio"][key] = value
                self.assertFalse(sections._audio(changed, row))
        for key, value in (("path", "bible/refs/other.wav"), ("sha256", "b" * 64), ("trackID", "")):
            with self.subTest(reported=key):
                changed = copy.deepcopy(row)
                changed["additionalAudio"][key] = value
                self.assertFalse(sections._audio(states, changed))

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
