"""Conformance fixtures of the native video lint against the conserved skill lint scripts.

The app never runs `lint_prompt.py`; `VideoPromptLintV1` ports its 3.6.0 and 3.8.2 revisions. This test
runs each conserved script on every fixture prompt of its revision and requires the fixture's expected
report, so the expectations the native port is tested against (`VideoPromptLintV1Tests`) are exactly
what the skill's script reports.
"""

import contextlib
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import sys
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]


def load_conserved_script(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    with mock.patch.object(sys, "dont_write_bytecode", True):
        loader.exec_module(module)
    return module


class LintPromptConformance:
    """The checks every revision runs; `VERSION` names its corpus and fixture folder."""

    VERSION = None

    @classmethod
    def setUpClass(cls):
        cls.corpus = ROOT / f"docs/production-knowledge/ai-film-production-{cls.VERSION}"
        path = ROOT / f"Tests/NexGenEngineTests/Fixtures/lint-prompt-{cls.VERSION}/conformance.json"
        cls.fixtures = json.loads(path.read_text(encoding="utf-8"))
        cls.script_path = ROOT / cls.fixtures["script"]
        cls.script = load_conserved_script("conserved_lint_prompt_" + cls.VERSION.replace(".", "_"), cls.script_path)

    def test_fixtures_name_the_conserved_script(self):
        digest = hashlib.sha256(self.script_path.read_bytes()).hexdigest()
        self.assertEqual(digest, self.fixtures["scriptSHA256"])
        plans = json.loads((self.corpus / "retrieval-plans.json").read_text(encoding="utf-8"))
        self.assertEqual(plans["lintReference"]["sha256"], digest)
        self.assertEqual(self.corpus / plans["lintReference"]["conservedAs"], self.script_path)

    def test_every_fixture_matches_the_script_report(self):
        names = [case["name"] for case in self.fixtures["cases"]]
        self.assertEqual(len(names), len(set(names)))
        for case in self.fixtures["cases"]:
            with self.subTest(case["name"]):
                report = self.script.lint(case["prompt"], music_bleed=case["music_bleed"])
                actual = json.loads(json.dumps(report, ensure_ascii=False))
                self.assertEqual(actual, case["expected"])

    def test_fixtures_cover_every_verdict_branch(self):
        expected = [case["expected"] for case in self.fixtures["cases"]]
        self.assertEqual({item["technique"] for item in expected}, {"A", "B", "C"})
        fails = [fail for item in expected for fail in item["fails"]]
        self.assertTrue(any(fail.startswith("negations ") for fail in fails))
        self.assertTrue(any(fail.startswith("absolute measures ") for fail in fails))
        self.assertTrue(any(fail.startswith("beats: ") for fail in fails))
        self.assertTrue(any(not item["fails"] for item in expected))
        self.assertTrue(any(case["music_bleed"] for case in self.fixtures["cases"]))
        self.assertTrue(any(item["double_mention_candidates"] for item in expected))
        self.assertTrue(any(item["numerals_outside_tc"] for item in expected))


class LintPrompt36ConformanceTests(LintPromptConformance, unittest.TestCase):
    VERSION = "3.6"


class LintPrompt38ConformanceTests(LintPromptConformance, unittest.TestCase):
    VERSION = "3.8"

    def test_every_fixture_matches_the_script_result_line(self):
        for case in self.fixtures["cases"]:
            with self.subTest(case["name"]):
                argv = ["lint_prompt"] + (["--music-bleed"] if case["music_bleed"] else [])
                output = io.StringIO()
                with mock.patch.object(sys, "stdin", io.StringIO(case["prompt"])), contextlib.redirect_stdout(output):
                    self.script.main(argv)
                results = [line for line in output.getvalue().splitlines() if line.startswith("Result: ")]
                self.assertEqual(results, ["Result: " + case["result"]])

    def test_every_earlier_prompt_is_checked_again(self):
        earlier = json.loads(
            (ROOT / "Tests/NexGenEngineTests/Fixtures/lint-prompt-3.6/conformance.json").read_text(encoding="utf-8")
        )
        prompts = {(case["prompt"], case["music_bleed"]) for case in self.fixtures["cases"]}
        self.assertTrue(all((case["prompt"], case["music_bleed"]) in prompts for case in earlier["cases"]))

    def test_each_changed_rule_has_a_prompt_the_earlier_script_counts_differently(self):
        earlier = load_conserved_script(
            "conserved_lint_prompt_earlier",
            ROOT / "docs/production-knowledge/ai-film-production-3.6/scripts/lint_prompt.py.source.txt",
        )
        changed = {
            "mixed-ban-keeps-ordinary-negation": "negations",
            "semicolon-and-colon-end-the-ban": "negations",
            "pad-is-no-music-alone": "negations",
            "technique-c-list-music-restated": "negations",
            "technique-c-list-carries-music": "music_statements",
            "quoted-numerals-are-check": "numerals_outside_tc",
        }
        cases = {case["name"]: case for case in self.fixtures["cases"]}
        for name, measure in changed.items():
            with self.subTest(name):
                case = cases[name]
                before = earlier.lint(case["prompt"], music_bleed=case["music_bleed"])
                self.assertNotEqual(before[measure], case["expected"][measure])


if __name__ == "__main__":
    unittest.main()
