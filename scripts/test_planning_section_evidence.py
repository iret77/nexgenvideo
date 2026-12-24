import copy
from pathlib import Path
import tempfile
import unittest

from planning_section_evidence import SECTIONS
from production_section_evidence import validate_section
from workspace_ui_sections import SECTIONS as REGISTERED


class PlanningSectionEvidenceTests(unittest.TestCase):
    """Each planning section is judged alone on its own rows; every check of the old planning case stays in one."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.root = Path(self.directory.name)

    def tearDown(self):
        self.directory.cleanup()

    def image(self, name):
        (self.root / name).write_bytes(b"\x89PNG\r\n\x1a\n" + b"fixture" * 200)
        return name

    def completed(self):
        return {"event": "completed", "case": "planning", "scale": 1.5}

    def section(self, section, **fields):
        return [{"event": "planning-section", "section": section, "scale": 1.5, "workflow": "core.production.v2", **fields},
                self.completed()]

    def rows(self, section):
        if section == "legacylocation":
            mappings = []
            for location, count in [("main_street", 9), ("sheriff_office", 9), ("desert_cliff", 8)]:
                settings = [f"{location}_angle_{number}" for number in range(1, count + 1)]
                mappings.append({"location": location, "settings": settings,
                    "recognizedText": "Storyboard settings " + " ".join(settings),
                    "frame": {"x": 270, "y": 100, "width": 340, "height": 200}})
            return [{"event": "legacy-location-mapping", "scale": 1.5,
                "viewport": {"x": 0, "y": 0, "width": 960, "height": 640}, "writer": "write_bible",
                "nativeApproval": "pipeline.overview.approve.bible", "renderedMappings": mappings,
                "storyboardSHA256Before": "2" * 64, "storyboardSHA256After": "2" * 64,
                "storyboardApprovalUnchanged": True, "bothSideColumnsOpen": True, "nextPhase": "shotlist",
                "legacyPackGateExercised": False,
                "screenshots": [self.image(f"scale-150-legacy-locations-{location}.png")
                    for location in ("main_street", "sheriff_office", "desert_cliff")]}, self.completed()]
        if section == "documents":
            from test_artifact_document_evidence import fixture
            directory = "scale-150-artifact-document"
            return self.section("documents", artifactDirectory=directory, artifactDocument=fixture(self.root / directory))
        if section == "script":
            return self.section("script", nativeScriptEdit=True, scriptRevision=2, titleFocusedBeforeClick=False,
                phaseBeforeApproval="script", phaseAfterApproval="storyboard",
                approvedPhases=["project_init", "brief", "production_design", "treatment", "script"],
                screenshots=[self.image("scale-150-planning-script.png")])
        if section == "storyboard":
            return self.section("storyboard", approvableWithoutSketch=True, laterPostponed=True, nativeSketchAssignment=True,
                assignedSketchSHA256="1" * 64, shownSketchSHA256="1" * 64, storyboardFingerprint="board1",
                animaticPlayedAndPaused=True, startTick=0, playedTick=12, pausedTick=12, endTick=240,
                viewBeforeBoard="animatic", boardShown=True, reapprovableAfterSketches=True,
                generatedSketchesTested=False,
                screenshots=[self.image(f"scale-150-planning-{name}.png") for name in ("missing-sketch", "sketches", "animatic")])
        return self.section("board", actualToolWriters=True, storyboardFingerprint="board1", activityDoesNotCoverApproval=True,
            approvalFrame={"x": 10, "y": 10, "width": 80, "height": 20},
            activityFrame={"x": 100, "y": 10, "width": 200, "height": 300},
            nativeApprovalAdvancedPhase=True, phaseBeforeApproval="storyboard", phaseAfterApproval="shot_planning",
            approvedPhases=["project_init", "brief", "production_design", "treatment", "script", "storyboard"],
            applyShownBefore=False, scriptRevision=2, shotIDsPreserved=True,
            screenshots=[self.image(f"scale-150-planning-{name}.png") for name in ("approval-with-activity", "shot-planning")])

    def assert_defects(self, section, defects):
        rows = self.rows(section)
        self.assertTrue(validate_section("planning", section, rows, self.root, 1.5)[0], section)
        for label, change in defects.items():
            changed = copy.deepcopy(rows)
            change(changed)
            with self.subTest(section=section, defect=label):
                self.assertFalse(validate_section("planning", section, changed, self.root, 1.5)[0])

    @staticmethod
    def change(key, value):
        return lambda changed: changed[0].__setitem__(key, value)

    def test_the_registered_sections_are_the_judged_ones(self):
        self.assertEqual(REGISTERED["planning"], SECTIONS)

    def test_legacy_location_requires_rendered_mapping_and_unchanged_approved_board(self):
        change = self.change
        self.assert_defects("legacylocation", {
            "mapping receipt missing": lambda changed: changed.pop(0),
            "mapping label not rendered": change("renderedMappings", []),
            "last setting not rendered": lambda changed: changed[0]["renderedMappings"][2].__setitem__(
                "recognizedText", "Storyboard settings desert_cliff_angle_1"),
            "mapping did not retain all 26 settings": lambda changed: changed[0]["renderedMappings"][1]["settings"].pop(),
            "approved bytes changed": change("storyboardSHA256After", "3" * 64),
            "approval rewound": change("storyboardApprovalUnchanged", False),
            "References did not advance": change("nextPhase", "bible"),
            "minimum viewport not used": change("viewport", {"width": 1380, "height": 950}),
            "side column hidden": change("bothSideColumnsOpen", False),
            "unperformed old pack load claimed": change("legacyPackGateExercised", True),
            "screenshot missing": lambda changed: changed[0]["screenshots"].pop(),
        })

    def test_documents_require_the_validated_artifact_document(self):
        self.assert_defects("documents", {
            "other directory": self.change("artifactDirectory", "elsewhere"),
            "document record differs": lambda changed: changed[0]["artifactDocument"].__setitem__("scale", 1.0),
        })

    def test_script_requires_the_native_edit_its_own_focus_and_the_approval(self):
        change = self.change
        self.assert_defects("script", {
            "script revision not published": change("scriptRevision", 1),
            "edit not native": change("nativeScriptEdit", False),
            "title focused before the click": change("titleFocusedBeforeClick", True),
            "approval did not advance": change("phaseAfterApproval", "script"),
            "approval history differs": change("approvedPhases", ["project_init", "brief", "script"]),
            "screenshot missing": lambda changed: changed[0]["screenshots"].pop(),
        })

    def test_storyboard_requires_later_sketch_playback_and_the_board_switch(self):
        change = self.change
        self.assert_defects("storyboard", {
            "not approvable without sketch": change("approvableWithoutSketch", False),
            "Later not recorded": change("laterPostponed", False),
            "other sketch shown": change("shownSketchSHA256", "2" * 64),
            "Animatic never advanced": change("playedTick", 0),
            "paused only at the natural end": change("pausedTick", 240),
            "started before the range": lambda changed: changed[0].update(startTick=-1, playedTick=0, pausedTick=0),
            "not approvable again after the sketches": change("reapprovableAfterSketches", False),
            "Board shown before its click": change("viewBeforeBoard", "board"),
            "Board not shown": change("boardShown", False),
            "screenshot missing": lambda changed: changed[0]["screenshots"].pop(),
        })

    def test_board_requires_clear_approval_its_advance_and_shot_planning(self):
        change = self.change
        self.assert_defects("board", {
            "activity covers approval": change("activityFrame", {"x": 50, "y": 0, "width": 200, "height": 300}),
            "approval did not advance": change("phaseAfterApproval", "storyboard"),
            "approval history differs": change("approvedPhases", ["project_init", "brief", "script", "storyboard"]),
            "tool writers differ": change("actualToolWriters", False),
            "Shot Planning controls shown before the draft": change("applyShownBefore", True),
            "edited Script revision lost": change("scriptRevision", 1),
            "shot ids lost": change("shotIDsPreserved", False),
        })

    def test_a_section_is_judged_only_on_its_own_rows(self):
        script = self.rows("script")
        for other in ("storyboard", "board", "documents"):
            with self.subTest(other=other):
                self.assertFalse(validate_section("planning", other, script, self.root, 1.5)[0])
        self.assertFalse(validate_section("planning", "script", self.rows("legacylocation"), self.root, 1.5)[0])
        failed = self.rows("script") + [{"event": "failed", "scale": 1.5, "reason": "broken on purpose"}]
        self.assertFalse(validate_section("planning", "script", failed, self.root, 1.5)[0])
        self.assertFalse(validate_section("planning", "unknown", script, self.root, 1.5)[0])
        foreign = script + [{"event": "completed", "case": "frames", "scale": 1.5}]
        self.assertFalse(validate_section("planning", "script", foreign, self.root, 1.5)[0])
        self.assertFalse(validate_section("planning", "script", script, self.root, 1.1)[0])


if __name__ == "__main__":
    unittest.main()
