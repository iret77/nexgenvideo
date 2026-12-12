import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("production_project_structure.py")


class ProjectStructureTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name) / "Example"
        self.treatment = self.root / "pipeline/treatment"
        self.plans = self.treatment / "causality"
        self.plans.mkdir(parents=True)
        (self.root / "pipeline/project.yaml").write_text("project: Synthetic\nmode: generic\n")
        self.chat = self.root / "chat"
        self.chat.mkdir()

    def report(self):
        return subprocess.run([sys.executable, SCRIPT, self.root], capture_output=True, text=True, timeout=5)

    def test_only_structural_information_survives_unknown_labels_and_paths(self):
        private = "PRIVATE-CANARY.wav"
        summary = {"title": private, "facts": [
            {"kind": "tempo", "state": "ok", "value": private}, {"kind": "note", "state": private, "note": private}]}
        messages = [{"role": "assistant", "blocks": [
            {"kind": "toolUse", "name": "mcp__test__show_result_summary", "input": json.dumps(summary)},
            {"kind": "toolUse", "name": private, "input": private}, {"kind": "text", "text": private}]},
            {"role": "user", "blocks": [], "userPresentation": {"typedText": private,
             "choiceRecord": {"selections": [{"label": "Task", "values": [private]}]}}},
            {"role": private, "blocks": [{"kind": private}], "userPresentation": {
             "workflowRecord": {"outcome": private, "attachmentNames": [private]},
             "hostStateRecord": {"state": private}}}]
        (self.chat / (private + ".json")).write_text(json.dumps({"title": private, "messages": messages}))
        for number in (1, 2):
            (self.treatment / f"v{number}.md").write_text(private)
        (self.plans / "v1.json").write_text(json.dumps({"draft": {"changeReview": {"checks": [
            {"verdict": "concern", "explanation": private}]}, "unresolvedDecisions": [{"question": private}]}}))
        result = self.report()
        self.assertEqual(result.returncode, 0)
        self.assertNotIn(private, result.stdout + result.stderr)
        structure = json.loads(result.stdout)
        self.assertEqual(structure["treatments"], [{"version": 1, "hasPlan": True, "openReviewPoints": 2},
                                                   {"version": 2, "hasPlan": False, "openReviewPoints": None}])
        session, = structure["sessions"]
        self.assertEqual(session["messages"], 3)
        self.assertEqual(session["tools"], {"other": 1, "show_result_summary": 1})
        self.assertEqual(session["resultSummaries"], [{"kind": "audioAnalysis", "factStates": {"ok": 1, "other": 1}}])
        self.assertEqual(session["decisions"], {"material": 1, "taskWithDirection": 1, "withTypedText": 1})

    def test_unreadable_or_linked_records_fail_without_echoing_content_or_paths(self):
        file = self.chat / "UNPUBLISHED-TITLE.json"
        file.write_text("invalid UNPUBLISHED-TITLE")
        for entry in ("malformed", "linked"):
            if entry == "linked":
                file.rename(self.root / "UNPUBLISHED-TITLE")
                file.symlink_to(self.root / "UNPUBLISHED-TITLE")
            result = self.report()
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
            self.assertEqual(result.stderr.strip(), "Project structure could not be read.")
