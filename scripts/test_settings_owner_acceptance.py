import copy
from pathlib import Path
import struct
import tempfile
import unittest

from settings_owner_acceptance import catalog_publication_evidence, refusal_evidence, restarted_update, screenshot_evidence


def png(width, height):
    return b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 13) + b"IHDR" + struct.pack(">II", width, height) + bytes(2048)


class ScreenshotEvidenceTests(unittest.TestCase):
    scale = 1.5
    window = ["settings-owner-150-0-general.png", "settings-owner-150-1-keychain-refused.png",
              "settings-owner-150-2-models-refreshing.png", "settings-owner-150-4-research-evidence.png",
              "settings-owner-150-5-agent-and-mcp.png", "settings-owner-150-7-storage.png",
              "settings-owner-150-8-reopened.png"]
    panel = "settings-owner-150-6-file-panel.png"
    project = "settings-owner-150-3-project-preferred-model.png"

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.output = Path(directory.name)

    def check(self, project_pixels=(440, 650), backing=1, record=None, interactions=None, window_pixels=(960, 640)):
        sizes = {name: window_pixels for name in self.window}
        sizes[self.panel] = (520, 300)
        sizes[self.project] = project_pixels
        for name, (width, height) in sizes.items():
            (self.output / name).write_bytes(png(width, height))
        evidence = {"screenshot": self.project, "viewport": [440, 650], "backingScale": backing, "interfaceScale": self.scale}
        evidence.update(record or {})
        if interactions is None:
            interactions = [{"kind": "verified-state", "label": "project settings capture", "evidence": evidence}]
        screenshot_evidence(self.output, interactions, list(sizes), self.scale)

    def test_project_settings_pass_at_the_inspector_viewport_and_backing_scale(self):
        self.check()
        self.check(project_pixels=(880, 1300), backing=2.0, window_pixels=(1920, 1280))

    def test_project_settings_at_another_size_fail(self):
        for pixels, backing in (((960, 640), 1), ((440, 650), 2), ((880, 1300), 1), ((441, 650), 1), ((440, 649), 1)):
            with self.subTest(pixels=pixels, backing=backing), self.assertRaises(AssertionError):
                self.check(project_pixels=pixels, backing=backing)

    def test_project_settings_without_their_exact_record_fail(self):
        for record in ({"viewport": [960, 640]}, {"interfaceScale": 1.0}, {"backingScale": 0}, {"backingScale": None},
                       {"backingScale": float("nan")}, {"screenshot": self.window[0]}):
            with self.subTest(record=record), self.assertRaises(AssertionError):
                self.check(record=record)
        with self.assertRaises(AssertionError):
            self.check(interactions=[])

    def test_settings_window_captures_keep_the_minimum_viewport(self):
        for pixels in ((899, 640), (960, 599), (440, 650)):
            with self.subTest(pixels=pixels), self.assertRaises(AssertionError):
                self.check(window_pixels=pixels)


class CatalogPublicationEvidenceTests(unittest.TestCase):
    passing = {"catalogPublication": {
        "syntheticEntries": 1600, "publications": 4, "publishedVideoModels": [1600, 1600, 1600, 1600],
        "heartbeatIntervalSeconds": 0.05, "heartbeatSamples": 120, "maximumMainThreadGapSeconds": 0.31,
        "maximumAllowedGapSeconds": 1.0,
    }}

    def changed(self, **fields):
        result = copy.deepcopy(self.passing)
        result["catalogPublication"].update(fields)
        return result

    def test_a_measured_realistic_catalog_without_stall_passes(self):
        self.assertEqual(catalog_publication_evidence(self.passing),
                         {"entries": 1600, "publications": 4, "maximumMainThreadGapSeconds": 0.31})

    def test_a_stall_of_one_second_or_more_fails(self):
        for gap in (1.0, 34.2):
            with self.assertRaises(AssertionError):
                catalog_publication_evidence(self.changed(maximumMainThreadGapSeconds=gap))

    def test_a_missing_or_unmeasured_case_fails(self):
        for result in ({}, self.changed(heartbeatSamples=0), self.changed(maximumMainThreadGapSeconds=None),
                       self.changed(maximumAllowedGapSeconds=5.0)):
            with self.assertRaises(AssertionError):
                catalog_publication_evidence(result)

    def test_a_small_or_single_publication_fails(self):
        for result in (self.changed(syntheticEntries=200), self.changed(publishedVideoModels=[1600, 1600, 900, 1600]),
                       self.changed(publications=2, publishedVideoModels=[1600, 1600]),
                       self.changed(publications=4, publishedVideoModels=[1600, 1600, 1600])):
            with self.assertRaises(AssertionError):
                catalog_publication_evidence(result)



class PackCaseEvidenceTests(unittest.TestCase):
    refused = {"version": "0.7.2", "engineContract": 13}
    sentence = "Built for a different version of NexGenVideo — update the pack."

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name) / "home"
        self.home.mkdir()

    def row(self, **changes):
        evidence = {"version": "0.7.2", "installed": False, "sentence": self.sentence, **changes}
        return {"kind": "verified-state", "label": "older contract refused", "evidence": evidence}

    def test_an_older_contract_is_refused_with_its_sentence_and_not_installed(self):
        self.assertEqual(refusal_evidence([self.row()], self.home, self.refused)["sentence"], self.sentence)
        for rows in ([], [self.row(installed=True)], [self.row(version="0.7.3")], [self.row(sentence="Damaged pack.")]):
            with self.subTest(rows=rows), self.assertRaises(AssertionError):
                refusal_evidence(rows, self.home, self.refused)
        (self.home / "Plugins/musicvideo/0.7.2.ngvpack").mkdir(parents=True)
        with self.assertRaises(AssertionError):
            refusal_evidence([self.row()], self.home, self.refused)

    def test_the_restarted_app_must_load_the_installed_update(self):
        target = {"id": "musicvideo", "version": "0.7.4"}
        app = self.home.parent / "app"
        app.write_text('#!/bin/sh\necho "SELFTEST_PACK_OK loaded musicvideo v$(basename "$NGV_SELFTEST_PACK" .ngvpack)"\nexit "$CODE"\n')
        app.chmod(0o755)
        environment = {"PATH": "/usr/bin:/bin", "CODE": "0"}
        with self.assertRaises(AssertionError):
            restarted_update(app, self.home, environment, target)
        (self.home / "Plugins/musicvideo/0.7.4.ngvpack").mkdir(parents=True)
        self.assertEqual(restarted_update(app, self.home, environment, target), "SELFTEST_PACK_OK loaded musicvideo v0.7.4")
        with self.assertRaises(AssertionError):
            restarted_update(app, self.home, {**environment, "CODE": "1"}, target)
        app.write_text('#!/bin/sh\necho "SELFTEST_PACK_OK loaded musicvideo v0.7.3"\n')
        with self.assertRaises(AssertionError):
            restarted_update(app, self.home, environment, target)


if __name__ == "__main__":
    unittest.main()
