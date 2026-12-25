import copy
import io
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from test_workspace_ui_v2_owner import owner_fixture

from workspace_ui_acceptance import (
    ALL_CASES, main, run_scale,
    activity_evidence, generic_nle_evidence, valid_production_workbench,
    POSTPRODUCTION_CONTROL_IDS, postproduction_control_evidence,
    POSTPRODUCTION_NATIVE_VALUES, POSTPRODUCTION_CAPTURE_LABELS, postproduction_native_evidence,
    native_lut_evidence,
)


class GenericNLEEvidenceTests(unittest.TestCase):
    def lut_inputs(self):
        value = {"firstSHA256": "c" * 64, "secondSHA256": "d" * 64,
                 "firstPath": "resources/luts/" + "c" * 64 + ".cube",
                 "secondPath": "resources/luts/" + "d" * 64 + ".cube", "readableName": "Look.cube", "selectedIntensity": 1,
                 "invalidError": "The LUT is unreadable or its stored bytes changed. Choose a valid .cube LUT, or remove the effect.",
                 **{key: True for key in ("cancelPreservedTimeline", "invalidFileVisible", "sameFilenameBytesPreserved",
                     "intensityBypassReset", "nativeUndoRedo", "playerItemCompositionVerified", "nativeSaveAndReopen", "exportGradeVerified")}}
        interactions = [{"kind": "file-panel", "path": name, "selectedURLVerified": True, "nativePathEditorVerified": True}
                        for name in ("Invalid.cube", "Look.cube", "Look.cube")]
        interactions += [{"kind": "file-panel-cancel"}]
        interactions += [{"kind": "text", "field": {"id": "inspector.lut.intensity",
            "actual": value, "expected": value, "requiresFocusExit": True, "focusLeftTarget": True,
            "ownsEditor": False, "stage": "commit-requested"}} for value in ("50", "100")]
        interactions += [{"kind": "pointer", "id": key} for key in (
            "inspector.adjust.bypass.LUTs", "inspector.adjust.bypass.LUTs", "inspector.reset.Reset luts")]
        images = ["generic-nle-150-lut-" + label + ".png" for label in ("invalid", "inverted", "intensity", "portable-replacement")]
        recovery_images = ["native-lut-recovery-150-" + label + ".png" for label in ("missing-on-open", "relinked")]
        value["legacyRecovery"] = {**{key: True for key in (
            "openedWithVisibleProblem", "nativeRemoveUndo", "nativeRelink", "nativeSaveAndReopen", "originalProjectPreserved",
            "replacementAbsentBeforeSave")},
            "originalPackageSHA256Before": "e" * 64, "originalPackageSHA256After": "e" * 64,
            "replacementSHA256": value["secondSHA256"], "screenshots": recovery_images,
            "interactions": [{"kind": "pointer", "id": key} for key in (
                "editor.lut.review", "inspector.lut.remove", "inspector.lut.relink")]
            + [{"kind": "keyboard", "characters": key} for key in ("z", "s")]
            + [{"kind": "file-panel", "path": "Look.cube", "selectedURLVerified": True, "nativePathEditorVerified": True}]}
        images += recovery_images
        return value, interactions, images

    def test_lut_evidence_requires_distinct_portable_bytes_and_native_path(self):
        value, interactions, images = self.lut_inputs()
        self.assertTrue(native_lut_evidence(value, interactions, images))
        for key in value:
            changed = dict(value)
            changed.pop(key)
            self.assertFalse(native_lut_evidence(changed, interactions, images))
        for index in range(len(interactions)):
            self.assertFalse(native_lut_evidence(value, interactions[:index] + interactions[index + 1:], images))
        for index in range(len(images)):
            self.assertFalse(native_lut_evidence(value, interactions, images[:index] + images[index + 1:]))
        self.assertFalse(native_lut_evidence({**value, "firstSHA256": value["secondSHA256"],
            "firstPath": value["secondPath"]}, interactions, images))
        for index in range(len(value["legacyRecovery"]["interactions"])):
            changed = copy.deepcopy(value)
            changed["legacyRecovery"]["interactions"].pop(index)
            self.assertFalse(native_lut_evidence(changed, interactions, images))

    def test_lut_recovery_requires_missing_resource_and_unchanged_original_package(self):
        value, interactions, images = self.lut_inputs()
        for key in ("openedWithVisibleProblem", "nativeRemoveUndo", "nativeRelink", "nativeSaveAndReopen",
                    "originalProjectPreserved", "replacementAbsentBeforeSave"):
            changed = copy.deepcopy(value)
            changed["legacyRecovery"][key] = False
            with self.subTest(key=key):
                self.assertFalse(native_lut_evidence(changed, interactions, images))
        for key in ("exportGradeVerified", "nativeSaveAndReopen"):
            with self.subTest(key=key):
                self.assertFalse(native_lut_evidence({**value, key: False}, interactions, images))
        for key, invalid in (("replacementAbsentBeforeSave", False), ("originalPackageSHA256Before", ""),
                             ("originalPackageSHA256After", "f" * 64)):
            changed = copy.deepcopy(value)
            changed["legacyRecovery"][key] = invalid
            self.assertFalse(native_lut_evidence(changed, interactions, images))
        self.assertFalse(native_lut_evidence({**value, "invalidError": "Choose a LUT."}, interactions, images))

    def finishing_inputs(self):
        fields = [{"kind": "text", "field": {"id": key, "expected": value, "actual": value,
                   "stage": "commit-requested", "commitInput": "Tab", "requiresFocusExit": True,
                   "focusLeftTarget": True, "ownsEditor": False, "window": 7}}
                  for key, values in POSTPRODUCTION_NATIVE_VALUES.items() for value in values]
        drags = [{"kind": "drag", "id": key, "window": 7, "start": [0.5, 0.5],
                  "end": [0.7, 0.4] if key.startswith("inspector.wheel.") else [0.5, 0.25]}
                 for key in ("inspector.wheel.Lift", "inspector.wheel.Gamma", "inspector.wheel.Gain",
                             *(["inspector.curve.canvas"] * 4), *(["inspector.hue-curve.canvas"] * 3))]
        segments = [{"kind": "segment-accessibility", "id": key, "item": channel}
                    for key, channels in (("inspector.curve.channel", ("Y", "R", "G", "B")),
                                          ("inspector.hue-curve.channel", ("Hue", "Sat", "Luma")))
                    for channel in channels]
        clicks = [{"kind": "pointer", "id": key} for key in (
            "inspector.transform.arrow.left.and.right", "inspector.transform.arrow.up.and.down",
            "inspector.adjust.bypass.Basic Correction", "inspector.adjust.bypass.Basic Correction",
            "inspector.reset.Reset basic correction", "inspector.wheel.level.Lift",
            "inspector.wheel.level.Gamma", "inspector.wheel.level.Gain")]
        images = [f"generic-nle-150-{index}-finishing-{label}.png"
                  for index, label in enumerate(POSTPRODUCTION_CAPTURE_LABELS)]
        return fields + drags + segments + clicks, images

    def test_finishing_labels_cannot_replace_native_inputs_and_captures(self):
        interactions, images = self.finishing_inputs()
        self.assertTrue(postproduction_native_evidence(interactions, images))
        for index, item in enumerate(interactions):
            with self.subTest(index=index, kind=item["kind"]):
                self.assertFalse(postproduction_native_evidence(interactions[:index] + interactions[index + 1:], images))
        for index in range(len(images)):
            self.assertFalse(postproduction_native_evidence(interactions, images[:index] + images[index + 1:]))
        for key, value in (("actual", "0"), ("focusLeftTarget", False), ("requiresFocusExit", False),
                           ("ownsEditor", True), ("stage", "type"), ("window", 9)):
            changed = copy.deepcopy(interactions)
            changed[0]["field"][key] = value
            self.assertFalse(postproduction_native_evidence(changed, images))
        self.assertFalse(postproduction_native_evidence(interactions + [interactions[0]], images))

    def test_finishing_requires_each_independent_control_and_render_restore(self):
        record = {"controls": sorted(POSTPRODUCTION_CONTROL_IDS),
                  "playerItemCompositionExposureAndWheels": True, "baselineRestored": True}
        self.assertTrue(postproduction_control_evidence(record))
        for control in POSTPRODUCTION_CONTROL_IDS:
            self.assertFalse(postproduction_control_evidence({**record,
                "controls": [item for item in record["controls"] if item != control]}))
        for key in ("playerItemCompositionExposureAndWheels", "baselineRestored"):
            self.assertFalse(postproduction_control_evidence({**record, key: False}))
        self.assertFalse(postproduction_control_evidence({**record, "controls": record["controls"] * 2}))

    @patch("workspace_ui_acceptance.rendered_postproduction_evidence", side_effect=lambda value, *_: (value == {"fixture": "bounded-post"}, []))
    @patch("workspace_ui_acceptance.color_reference_evidence", side_effect=lambda value, *_: (value == {"fixture": "bounded-color"}, []))
    def test_native_round_trip_requires_real_inputs_decode_and_visible_captures(self, color_check, rendered_check):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            finishing_interactions, finishing_images = self.finishing_inputs()
            lut, lut_interactions, lut_images = self.lut_inputs()
            images = [f"native-{index}.png" for index in range(6)] + finishing_images + lut_images
            for name in images:
                (output / name).write_bytes(b"\x89PNG\r\n\x1a\n" + b"image" * 250)
            interactions = [{"kind": "keyboard", "characters": key} for key in ("k", "z", "Z", "c", "v", "s")]
            interactions += finishing_interactions + lut_interactions
            record = {"event": "generic-nle", "scale": 1.5, "requestedViewport": [960, 640], "viewport": [960, 640],
                      "decodedFrames": 240, "durationSeconds": 8, "motionPixels": 50,
                      "finishingControls": {"controls": sorted(POSTPRODUCTION_CONTROL_IDS),
                          "playerItemCompositionExposureAndWheels": True, "baselineRestored": True},
                      "screenshots": images, "interactions": interactions, "nativeLUT": lut, "colorReference": {"fixture": "bounded-color"}, "renderedPostproduction": {"fixture": "bounded-post"},
                      **{key: True for key in ("nativeImport", "libraryImportDidNotInsert", "nativeSourceInsert",
                          "nativeSplitUndoRedo", "nativeClipboardUndoRedo", "nativePostproduction",
                          "nativeExportAndPoster", "visibleQC", "nativeSaveAndReopen", "noProductionEnrollment",
                          "splitBoundaryVerified", "unsavedBaselineVerified")},
                      **{key: "a" * 64 for key in ("timelineSHA256", "outputSHA256", "posterSHA256")}}
            completed = {"event": "completed", "case": "genericnle", "scale": 1.5}
            self.assertTrue(generic_nle_evidence([record, completed], output, 1.5)[0])
            for field, value in (("motionPixels", 0), ("decodedFrames", 239), ("colorReference", None), ("renderedPostproduction", None),
                                 *((key, False) for key in ("nativeImport", "libraryImportDidNotInsert", "nativeSourceInsert",
                                     "nativeSplitUndoRedo", "nativeClipboardUndoRedo", "nativePostproduction", "nativeExportAndPoster",
                                     "visibleQC", "nativeSaveAndReopen", "noProductionEnrollment", "splitBoundaryVerified",
                                     "unsavedBaselineVerified")),
                                 ("durationSeconds", 8.1), ("posterSHA256", ""), ("finishingControls", {}), ("interactions", interactions[:5]),
                                 ("screenshots", images[:5]), ("viewport", [1470, 950]), ("viewport", [959, 640]),
                                 ("requestedViewport", [1470, 950]), ("requestedViewport", None)):
                with self.subTest(field=field):
                    self.assertFalse(generic_nle_evidence([{**record, field: value}, completed], output, 1.5)[0])
            self.assertFalse(generic_nle_evidence([record], output, 1.5)[0])
            self.assertFalse(generic_nle_evidence([record, completed, {"event": "failed"}], output, 1.5)[0])


class ActivityEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.output = Path(self.directory.name)
        self.row = {"event": "production-activity", "scale": 1.5,
                    "inspectorRestored": True, "preferencesPreserved": True, "workspaceTransitions": True,
                    "expectedInspectorShotID": "shot-first", "restoredInspectorShotID": "shot-first",
                    "minimumViewport": {"width": 960, "height": 640}, "decisions": [], "screenshots": []}
        for operation in ("decline", "approve", "rewind"):
            name = f"activity-{operation}.png"
            (self.output / name).write_bytes(b"\x89PNG\r\n\x1a\nfixture")
            self.row["screenshots"].append(name)
            self.row["decisions"].append({"operation": operation, "phase": "storyboard",
                "nextPhaseAfter": "shot_planning" if operation == "approve" else "storyboard",
                "controlID": "agent.gate.decline" if operation == "decline" else "agent.gate.approve",
                "activityStayedOpen": True, "disjointControls": True, "nativeClick": True,
                "gatesBeforeSHA256": "a" * 64, "gatesAfterSHA256": ("a" if operation == "decline" else "b") * 64,
                "activityFrame": {"x": 700, "y": 0, "width": 260, "height": 600},
                "primaryFrame": {"x": 500, "y": 500, "width": 180, "height": 40},
                "declineFrame": {"x": 250, "y": 500, "width": 100, "height": 40}})

        self.row["activityNavigation"] = []
        for workspace in ("media", "edit", "postproduction", "export"):
            captures = [f"return-{workspace}-popover.png", f"return-{workspace}-production.png"]
            for name in captures:
                (self.output / name).write_bytes(b"\x89PNG\r\n\x1a\nfixture")
            self.row["activityNavigation"].append({
                "sourceWorkspace": workspace, "destinationWorkspace": "production", "phase": "storyboard",
                "decisionBeforeID": "pending-storyboard", "decisionAfterID": "pending-storyboard",
                "controlID": "agent.go-to-decision", "documentWindowNumber": 1,
                "popoverWindowNumber": 2, "clickWindowNumber": 2, "popoverClosed": True,
                "approveEnabled": True, "declineEnabled": True,
                "primaryFrame": {"x": 500, "y": 500, "width": 180, "height": 40},
                "declineFrame": {"x": 250, "y": 500, "width": 100, "height": 40},
                "gatesBeforeSHA256": "a" * 64, "gatesAfterSHA256": "a" * 64,
                "screenshots": captures})

    def test_native_decisions_need_disjoint_controls_and_matching_gate_changes(self):
        self.assertTrue(activity_evidence([self.row], self.output, 1.5)[0])
        for field, value in (("nativeClick", False), ("activityStayedOpen", False),
                             ("gatesAfterSHA256", "a" * 64), ("phase", "brief"), ("nextPhaseAfter", "storyboard"),
                             ("primaryFrame", {"x": 750, "y": 500, "width": 180, "height": 40})):
            with self.subTest(field=field):
                changed = copy.deepcopy(self.row)
                changed["decisions"][1][field] = value
                self.assertFalse(activity_evidence([changed], self.output, 1.5)[0])

    def test_restored_inspector_must_show_the_selected_current_shot(self):
        for field, value in (("restoredInspectorShotID", "shot-other"), ("restoredInspectorShotID", ""),
                             ("expectedInspectorShotID", "verse1.01"), ("inspectorRestored", False)):
            with self.subTest(field=field, value=value):
                changed = copy.deepcopy(self.row)
                changed[field] = value
                if field == "expectedInspectorShotID":
                    changed["restoredInspectorShotID"] = value
                self.assertFalse(activity_evidence([changed], self.output, 1.5)[0])

    def test_missing_scale_restoration_or_capture_cannot_pass(self):
        self.assertFalse(activity_evidence([self.row], self.output, 1.0)[0])
        self.row["preferencesPreserved"] = False
        self.assertFalse(activity_evidence([self.row], self.output, 1.5)[0])
        self.row["preferencesPreserved"] = True
        self.row["screenshots"][0] = "missing.png"
        self.assertFalse(activity_evidence([self.row], self.output, 1.5)[0])

    def test_popover_return_requires_all_workspaces_same_decision_gates_and_native_window(self):
        valid, images = activity_evidence([self.row], self.output, 1.5)
        self.assertTrue(valid)
        self.assertEqual(images, self.row["screenshots"] + [
            f"return-{workspace}-{state}.png" for workspace in ("media", "edit", "postproduction", "export")
            for state in ("popover", "production")])
        for field, value in (("destinationWorkspace", "edit"), ("phase", "brief"),
                             ("decisionAfterID", "different-request"), ("gatesAfterSHA256", "b" * 64),
                             ("gatesBeforeSHA256", "c" * 64), ("popoverClosed", False),
                             ("approveEnabled", False), ("declineEnabled", False),
                             ("clickWindowNumber", 1), ("popoverWindowNumber", 1),
                             ("primaryFrame", {"x": 250, "y": 500, "width": 180, "height": 40}),
                             ("primaryFrame", {"x": 950, "y": 500, "width": 180, "height": 40}),
                             ("screenshots", ["missing.png", "return-media-production.png"])):
            with self.subTest(field=field):
                changed = copy.deepcopy(self.row)
                changed["activityNavigation"][0][field] = value
                self.assertFalse(activity_evidence([changed], self.output, 1.5)[0])
        for workspace in ("media", "edit", "postproduction", "export"):
            changed = copy.deepcopy(self.row)
            changed["activityNavigation"] = [item for item in changed["activityNavigation"]
                if item["sourceWorkspace"] != workspace]
            self.assertFalse(activity_evidence([changed], self.output, 1.5)[0])
        changed = copy.deepcopy(self.row)
        changed["activityNavigation"].reverse()
        self.assertFalse(activity_evidence([changed], self.output, 1.5)[0])
        changed = copy.deepcopy(self.row)
        changed["activityNavigation"][1]["decisionBeforeID"] = "other-request"
        changed["activityNavigation"][1]["decisionAfterID"] = "other-request"
        self.assertFalse(activity_evidence([changed], self.output, 1.5)[0])
        changed = copy.deepcopy(self.row)
        changed["activityNavigation"][0]["gatesBeforeSHA256"] = "c" * 64
        changed["activityNavigation"][0]["gatesAfterSHA256"] = "c" * 64
        self.assertFalse(activity_evidence([changed], self.output, 1.5)[0])
        changed = copy.deepcopy(self.row)
        changed["activityNavigation"][1]["documentWindowNumber"] = 3
        self.assertFalse(activity_evidence([changed], self.output, 1.5)[0])
        changed = copy.deepcopy(self.row)
        del changed["activityNavigation"]
        self.assertFalse(activity_evidence([changed], self.output, 1.5)[0])


class FilmReviewEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.output = Path(self.directory.name)

    def film_rows(self, scale=1.0):
        return owner_fixture(self.output, scale)

    def write_film_images(self):
        owner_fixture(self.output)

    def film_section_launch(self, calls, code=0, start=True):
        """One app process per film section; each reports its section result and completes."""
        def launch(command, **kwargs):
            self.assertEqual(command, ["fixture-app", "-ApplePersistenceIgnoreState", "YES",
                                       "-AppleLanguages", "(en)", "-AppleLocale", "en_US"])
            environment = kwargs["env"]
            self.assertEqual(environment["NGV_WORKSPACE_UI_CASE"], "filmreview")
            scale = float(environment["NGV_WORKSPACE_UI_SCALE"])
            calls.append((scale, environment["NGV_WORKSPACE_UI_SECTION"], kwargs["timeout"]))
            rows = ([{"event": "started", "case": "filmreview", "scale": scale, "restorationIgnored": True}] if start else []) + [
                {"event": "production-v2-section", "section": environment["NGV_WORKSPACE_UI_SECTION"], "scale": scale},
                {"event": "completed", "case": "filmreview", "scale": scale}]
            return SimpleNamespace(returncode=code, stdout="\n".join(map(json.dumps, rows)))
        return launch

    def test_film_scope_runs_each_section_at_its_long_case_scales_without_claiming_full_workspace_acceptance(self):
        from workspace_native_case import SECTION_TIMEOUT_SECONDS
        from workspace_ui_sections import SECTIONS
        self.output = self.output / "fresh-scope"
        calls = []
        judged = []
        def section(case, name, rows, output, scale):
            judged.append((case, name, scale))
            return True, [f"scale-{round(scale * 100)}-owner-v2-mixed-{name}/actual-window.png"]
        with patch("workspace_ui_acceptance.subprocess.run", side_effect=self.film_section_launch(calls)), \
                patch("production_section_evidence.validate_section", side_effect=section), patch("sys.stdout", new=io.StringIO()):
            self.assertEqual(main(["fixture-app", str(self.output), "--scope", "filmreview"]), 0)
        expected = [(scale, name) for scale in (1.0, 1.5) for name in SECTIONS["filmreview"]]
        self.assertEqual([(scale, name) for scale, name, _ in calls], expected)
        self.assertTrue(all(timeout == SECTION_TIMEOUT_SECONDS for _, _, timeout in calls))
        self.assertEqual(judged, [("filmreview", name, scale) for scale, name in expected])
        report = json.loads((self.output / "result.json").read_text())
        self.assertTrue(report["completed"])
        self.assertFalse(report["fullWorkspaceAcceptance"])
        self.assertEqual(report["scope"], "filmreview")
        self.assertEqual(report["selectedCases"], ["filmreview"])
        self.assertEqual(report["unexecutedCases"], [case for case in ALL_CASES if case != "filmreview"])
        self.assertEqual([run["scale"] for run in report["runs"]], [1.0, 1.5])
        for run in report["runs"]:
            self.assertEqual(run["scope"], "filmreview")
            self.assertEqual(len(run["screenshots"]), len(SECTIONS["filmreview"]))

    def test_film_scope_requires_every_section_to_start_exit_and_pass(self):
        from workspace_ui_sections import SECTIONS
        for failure in ("exit", "missing-start", "one-section"):
            with self.subTest(failure=failure):
                calls = []
                rejected = "take" if failure == "one-section" else None
                with patch("workspace_ui_acceptance.subprocess.run", side_effect=self.film_section_launch(
                        calls, code=1 if failure == "exit" else 0, start=failure != "missing-start")), \
                        patch("production_section_evidence.validate_section",
                              side_effect=lambda case, name, *args: (name != rejected, [])):
                    result = run_scale("fixture-app", self.output, 1.0, "filmreview")
                self.assertFalse(result["completed"])
                # A failing section does not stop the others from running.
                self.assertEqual([name for _, name, _ in calls], list(SECTIONS["filmreview"]))

    def test_scope_rejects_retained_evidence_before_launch(self):
        (self.output / "film.mp4").write_bytes(b"retained")
        with patch("workspace_ui_acceptance.subprocess.run") as process, self.assertRaises(ValueError):
            main(["fixture-app", str(self.output), "--scope", "filmreview"])
        process.assert_not_called()

    def test_filmflow_uses_the_full_phase_timeout(self):
        with patch("workspace_ui_acceptance.subprocess.run", return_value=SimpleNamespace(returncode=1, stdout="")) as process:
            result = run_scale("fixture-app", self.output, 1.0, "filmflow")
        self.assertFalse(result["completed"])
        self.assertEqual(process.call_args.kwargs["timeout"], 600)

    def test_default_scope_keeps_every_case_and_requires_non_film_evidence(self):
        from workspace_native_case import validate_processes
        rows = self.film_rows()
        called = []
        envelopes = {}
        def case_output(case):
            starts = [{"event": "started", "case": case, "scale": 1.0, "restorationIgnored": True}
                      for _ in range(3 if case == "generationrecovery" else 2 if case == "exportrecovery" else 1)]
            completions = [{"event": "completed", "case": case, "scale": 1.0}
                           for _ in range(3 if case == "generationrecovery" else 1)]
            events = starts + copy.deepcopy(rows[:-1]) + completions
            self.assertTrue(validate_processes(case, events, 1.0))
            envelopes[case] = events
            return "\n".join(map(json.dumps, events))
        def launch(command, **kwargs):
            case = kwargs["env"]["NGV_WORKSPACE_UI_CASE"]
            called.append(case)
            return SimpleNamespace(returncode=0, stdout=case_output(case))
        def recovery(case):
            def run(*args):
                called.append(case)
                return case_output(case), 0
            return run
        with patch("workspace_ui_acceptance.subprocess.run", side_effect=launch), \
             patch("workspace_ui_acceptance.run_generation_recovery", side_effect=recovery("generationrecovery")), \
             patch("workspace_ui_acceptance.run_export_recovery", side_effect=recovery("exportrecovery")):
            result = run_scale("fixture-app", self.output, 1.0)
        from workspace_ui_sections import SECTIONS
        # A migrated case starts once per section.
        self.assertEqual(called, [case for case in ALL_CASES if case != "embeddedtools" for _ in SECTIONS.get(case, (None,))])
        self.assertEqual(set(envelopes), set(ALL_CASES) - {"embeddedtools"})
        self.assertEqual(result["scope"], "all")
        self.assertFalse(result["completed"])
        # The same launches pass for the film alone once its sections are judged valid: the full scope failed on the other cases.
        with patch("workspace_ui_acceptance.subprocess.run", return_value=SimpleNamespace(
                returncode=0, stdout=case_output("filmreview"))), \
                patch("production_section_evidence.validate_section", return_value=(True, [])):
            positive = run_scale("fixture-app", self.output, 1.0, "filmreview")
        self.assertTrue(positive["completed"])

    def test_unknown_scope_fails_before_launch(self):
        with patch("workspace_ui_acceptance.subprocess.run") as process, patch("sys.stderr", new=io.StringIO()):
            with self.assertRaises(ValueError):
                run_scale("fixture-app", self.output, 1.0, "unknown")
            with self.assertRaises(SystemExit) as error:
                main(["fixture-app", str(self.output), "--scope", "unknown"])
        self.assertEqual(error.exception.code, 2)
        process.assert_not_called()

    @staticmethod
    def current_workbench():
        actions = ["A red circle crosses a pale wall.", "A blue square fills the blank frame."]
        shots = ["shot-first", "shot-second"]
        row = {key: True for key in ("threeColumns", "noTimelineOrEmptyPreview", "shotInspectorBound",
                                    "twoStoryboardShots", "statusVisible")}
        row["screenshots"] = ["init.png", "brief.png", "storyboard.png"]
        row["productionContract"] = "core.production.v2"
        row["workflowPhases"] = ["project_init", "brief", "production_design", "treatment", "script", "storyboard",
                                 "shot_planning", "bible", "shotlist", "sanity", "frames", "render_review", "render"]
        row["productionScreens"] = [
            {"phase": phase, "screenshot": name, "enrollmentOffered": False, "workflowSidebarShown": True}
            for phase, name in zip(("project_init", "brief", "storyboard"), row["screenshots"])]
        row["plannedShotIDs"] = shots
        row["shotInspectorSelections"] = [
            {"shotID": shot, "inspectorShotID": shot, "controlID": f"storyboard.shot.{shot}", "rawFieldsAbsent": True,
             "previousSelectionAbsent": True, "sketchSHA256": digit * 64, "shownSketchSHA256": digit * 64,
             "renderedFields": [{"label": label, "value": value} for label, value in (
                 ("Starts at", start), ("Duration", "0:04"), ("Shot scale", "Wide"), ("Camera view", "Frontal"),
                 ("Composition", "Shape centered against an uncluttered pale background."),
                 ("Moment 1 \u00b7 0:00", action))]}
            for shot, start, action, digit in zip(shots, ("0:00", "0:04"), actions, ("e", "f"))
        ]
        return row

    def test_storyboard_inspector_requires_rendered_fields_for_both_native_selections(self):
        row = self.current_workbench()
        self.assertTrue(valid_production_workbench(row))
        for change in ("missing-fields", "stale-selection", "raw-key", "unbound-inspector", "sketch-not-shown",
                       "shared-sketch", "legacy-shot", "duplicate-shot"):
            broken = copy.deepcopy(row)
            second = broken["shotInspectorSelections"][1]
            if change == "missing-fields":
                second["renderedFields"] = []
            elif change == "stale-selection":
                second["shotID"] = second["inspectorShotID"] = "shot-first"
            elif change == "raw-key":
                second["renderedFields"][-1] = {"label": "moment-2", "value": "A blue square fills the blank frame."}
            elif change == "unbound-inspector":
                second["inspectorShotID"] = "shot-first"
            elif change == "sketch-not-shown":
                second["shownSketchSHA256"] = "missing"
            elif change == "shared-sketch":
                second["sketchSHA256"] = second["shownSketchSHA256"] = "e" * 64
            elif change == "legacy-shot":
                broken["plannedShotIDs"][1] = "chorus1.01"
            else:
                broken["plannedShotIDs"][1] = "shot-first"
            with self.subTest(change=change):
                self.assertFalse(valid_production_workbench(broken))

    def test_workbench_requires_the_current_workflow_without_the_legacy_update(self):
        row = self.current_workbench()
        self.assertTrue(valid_production_workbench(row))
        for change in ("enrollment", "sources", "missing-screen", "legacy-contract", "legacy-phases", "legacy-flag"):
            broken = copy.deepcopy(row)
            if change == "enrollment":
                broken["productionScreens"][2]["enrollmentOffered"] = True
            elif change == "sources":
                broken["productionScreens"][0]["workflowSidebarShown"] = False
            elif change == "missing-screen":
                broken["productionScreens"].pop()
            elif change == "legacy-contract":
                broken["productionContract"] = ""
            elif change == "legacy-phases":
                broken["workflowPhases"] = ["project_init", "brief", "production_design", "treatment", "storyboard",
                                            "bible", "shotlist", "sanity", "frames", "render"]
            else:
                del broken["twoStoryboardShots"]
                broken["twoStoryboardSections"] = True
            with self.subTest(change=change):
                self.assertFalse(valid_production_workbench(broken))


if __name__ == "__main__":
    unittest.main()
