"""Conformance fixtures of the native video lint against the conserved skill 3.6.0 lint script.

The app never runs `lint_prompt.py`; `VideoPromptLintV1` ports it. This test runs the conserved
script on every fixture prompt and requires the fixture's expected report, so the expectations the
native port is tested against (`VideoPromptLintV1Tests`) are exactly what the skill's script reports.
"""

import hashlib
import importlib.machinery
import importlib.util
import json
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "Tests/NexGenEngineTests/Fixtures/lint-prompt-3.6/conformance.json"
CORPUS = ROOT / "docs/production-knowledge/ai-film-production-3.6"


def load_conserved_script(path):
    loader = importlib.machinery.SourceFileLoader("conserved_lint_prompt_3_6_0", str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


class LintPromptConformanceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.fixtures = json.loads(FIXTURES.read_text(encoding="utf-8"))
        cls.script_path = ROOT / cls.fixtures["script"]
        cls.script = load_conserved_script(cls.script_path)

    def test_fixtures_name_the_conserved_script(self):
        digest = hashlib.sha256(self.script_path.read_bytes()).hexdigest()
        self.assertEqual(digest, self.fixtures["scriptSHA256"])
        plans = json.loads((CORPUS / "retrieval-plans.json").read_text(encoding="utf-8"))
        self.assertEqual(plans["lintReference"]["sha256"], digest)
        self.assertEqual(CORPUS / plans["lintReference"]["conservedAs"], self.script_path)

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


if __name__ == "__main__":
    unittest.main()
