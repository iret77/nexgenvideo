import copy
import json
from pathlib import Path
import tempfile
import unittest

from model_choice_evidence import model_choice_evidence


class ModelChoiceEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.selected = "fal-ai/nano-banana-pro/edit"
        current = "fal-ai/gpt-image-2.5/flare/edit"
        ids = ["fal-ai/nano-banana-2/edit", current, "flux", "sunburst", self.selected, "legacy"]
        titles = ["Nano Banana 2", "GPT Image (current)", "Flux", "Sunburst", "Nano Banana Edit · Pro", "Nano Banana Edit · Legacy"]
        rows = [{"id": key, "title": title, "text": title + "\nPrice unknown"} for key, title in zip(ids, titles)]
        rows[0]["text"] = "Recommended\nIt preserves the subject while changing the lighting.\nfrom 4 credits per image"
        def pointer(identifier):
            return {"kind": "pointer", "id": identifier, "localMonitorDownObserved": True,
                "nativeInput": {"status": "delivered", "ownedDownPosted": True, "ownedUpPosted": True,
                    "buttonDownObserved": True, "buttonReleased": True, "cleanupUpPosted": False, "tag": 17,
                    "posted": [{"type": 1, "tag": 17, "cleanup": False, "postedUptime": 1},
                               {"type": 2, "tag": 17, "cleanup": False, "postedUptime": 2}],
                    "received": [{"type": 1, "tag": 17, "buttonDown": True, "observedUptime": 1.5}]}}
        self.recorded = {"scale": 1.5, "viewport": {"width": 960, "textScale": 1.5},
            "shortlistRows": rows[:4], "fullRows": rows, "searchRows": rows[:1] + rows[4:], "families": ["Nano Banana", "GPT Image", "Flux"],
            "selectedFullListID": self.selected, "selectedShortlistID": self.selected, "projectModel": self.selected,
            "currentTitleAfterSelection": titles[1], "oneTimeScope": "selected", "alwaysScope": "selected",
            "oneTimeIDs": [self.selected], "otherShortlistID": "flux", "progress": "driver.json",
            "screenshots": ["short.png", "all.png", "search.png", "scope.png"],
            "briefQuestionScreenshot": "brief-question-0-image-model-and-director-pattern.png",
            "interactions": [{"kind": "text", "field": {"id": "agent.model.search", "expected": "Nano Banana Edit", "actual": "Nano Banana Edit"}},
                pointer("agent.dialog.choice.model." + self.selected), pointer("agent.dialog.confirm"),
                pointer("agent.dialog.choice.model.flux"), pointer("agent.dialog.choice.model." + self.selected),
                pointer("agent.dialog.choice.scope.always"), pointer("agent.dialog.confirm")]}
        self.write("preferences-before.json", {"schema": 1, "preferred": {"image_edit": current}})
        self.write("preferences-once.json", {"schema": 1, "preferred": {"image_edit": current}})
        self.write("model-preferences.json", {"schema": 1, "preferred": {"image_edit": self.selected}})

    def write(self, name, value):
        (self.root / name).write_text(json.dumps(value))

    def validate(self, recorded=None):
        value = recorded if recorded is not None else self.recorded
        self.write("model-choice-result.json", value)
        self.write("driver.json", {"interactions": value["interactions"], "screenshots": value["screenshots"]})
        return model_choice_evidence([{**value, "event": "model-choice-owner", "os": "synthetic parser fixture"}], self.root, 1.5)[0]

    def test_synthetic_complete_join_passes(self):
        self.assertTrue(self.validate())

    def test_missing_owned_up_or_tagged_down_fails(self):
        for field in ("ownedUpPosted", "ownedDownPosted", "buttonDownObserved", "buttonReleased"):
            value = copy.deepcopy(self.recorded)
            value["interactions"][2]["nativeInput"][field] = False
            self.assertFalse(self.validate(value))
        value = copy.deepcopy(self.recorded)
        value["interactions"][2]["nativeInput"]["received"] = []
        self.assertFalse(self.validate(value))

    def test_missing_native_search_or_shortlist_click_fails(self):
        for index in (0, 3, 4):
            value = copy.deepcopy(self.recorded)
            value["interactions"].pop(index)
            self.assertFalse(self.validate(value))

    def test_one_time_mutation_and_wrong_saved_project_model_fail(self):
        self.write("preferences-once.json", {"schema": 1, "preferred": {"image_edit": self.selected}})
        self.assertFalse(self.validate())
        self.write("preferences-once.json", json.loads((self.root / "preferences-before.json").read_text()))
        self.write("model-preferences.json", {"schema": 1, "preferred": {"image_edit": "wrong"}})
        self.assertFalse(self.validate())

    def test_search_that_hides_the_selected_model_fails(self):
        self.recorded["searchRows"] = [self.recorded["fullRows"][2]] + self.recorded["searchRows"][1:]
        self.assertFalse(self.validate())

    def test_current_marker_cannot_follow_pending_selection(self):
        self.recorded["currentTitleAfterSelection"] = "Nano Banana Edit · Pro (current)"
        self.assertFalse(self.validate())


if __name__ == "__main__":
    unittest.main()
