import copy
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from app_nle_owner_evidence import APP_MENUS, CAPTURES, DIALOGS, ROOT_FLAGS, EDIT_FLAGS, VIEW_FLAGS, HELP_FLAGS, app_nle_owner_evidence, validate


class AppNLEEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.output = Path(self.temporary.name)
        self.name = "app-nle-owner-150"
        directory = self.output / self.name
        directory.mkdir()
        image = b"\x89PNG\r\n\x1a\n" + b"unit-fixture" * 150
        movie = b"unit-only-output-bytes"
        (directory / "capture.png").write_bytes(image)
        (directory / "film.mp4").write_bytes(movie)
        image_sha, movie_sha = hashlib.sha256(image).hexdigest(), hashlib.sha256(movie).hexdigest()
        source_ids = ["source-a", "source-b"]
        controls = {"home.new", "home.open", "project.settings.open", "preview.capture-frame",
            "preview.canvas", "preview.transport.play.fill", "preview.transport.pause.fill", "timeline.zoom.in", "timeline.zoom.out",
            "inspector.crop.edit", "project.mismatch.keep", "editor.panel.sidebar", "editor.panel.inspector",
            "source.overwrite.source-b", "source.clear.source-b"}
        controls |= {"editor.workspace." + key for key in ("media", "production", "postproduction", "export", "edit")}
        controls |= {"source." + kind + "." + asset for asset in source_ids for kind in ("in", "out", "insert")}
        dialogs = self.write_dialog_report(DIALOGS)
        interactions = dialogs[:1] + [{"kind": "pointer", "id": key} for key in sorted(controls)]
        interactions += [{"kind": "verified-state", "label": "application-menu", "evidence": {"path": path, "closed": True}}
            for path in sorted(APP_MENUS)]
        interactions += [{"kind": "menu", "id": key, "item": value, "closed": True} for key, value in (
            ("project.settings.Aspect Ratio", "9:16"), ("project.settings.Resolution", "720p"),
            ("project.settings.Frame Rate", "25 fps"), ("project.settings.Frame Rate", "30 fps"),
            ("preview.zoom", "200%"), ("preview.zoom", "50%"), ("preview.zoom", "Fit"))]
        interactions += [{"kind": "context-menu", "path": [value], "closed": True} for value in (
            "Reveal in Finder", "Remove from Recents", "Delete Project", "Previous Preview", "Next Preview",
            "Close Source", "Clear Source History", "Rename")]
        interactions += [{"kind": "keyboard", "characters": key} for key, count in {"a": 2, "x": 2, "c": 1, "v": 2, "z": 8, "Z": 6}.items() for _ in range(count)]
        interactions += [{"kind": "verified-state", "label": "native-drag", "evidence": {"target": target, "from": [10, 10], "to": [20, 20]}}
            for target in ("editor.splitter", "track.height", "preview.transform.move", "preview.crop.corner")]
        interactions += [{"kind": "verified-state", "label": "native-clip-menu", "evidence": {"item": item, "closed": True}}
            for item in ("Link", "Unlink")]
        original, copied = "00000000-0000-4000-8000-000000000001", "00000000-0000-4000-8000-000000000002"
        typography = {"id": "media.rename.source-a", "effectiveScale": 1.5, "ownerFontPointSize": 19.5,
            "editorFontPointSize": 19.5, "ownsEditor": True, "viewport": [960, 640], "backingScale": 2}
        states = {
            "native-interface-typography": typography,
            "native-viewer-wheel": {"input": "command-wheel-then-plain-wheel", "zoom": 2,
                "anchoredOffset": [2, 2], "pannedOffset": [3, 3], "timelineUnchanged": True},
            "native-pan-overlay-isolation": {"transformDragged": True, "cropDragged": True, "exactUndo": True, "restoredTimelineSHA256": "a" * 64},
            "native-track-controls": {"visibility": True, "mute": True, "syncLock": True, "exactUndoRedo": True, "heightBefore": 50, "heightAfter": 74},
            "native-project-persistence": {"newID": original, "saveAsID": copied, "originalPreserved": True,
                "copyReadbackEqual": True, "removedRecentFilePreserved": True, "confirmedCopyInTrash": True},
            "text-versus-timeline-clipboard": {"textUndoIsolated": True, "cutUndoRedo": True, "pastePreservedSourceAndLink": True},
            "finder-project-selection": {"exactSelectedURL": True},
        }
        interactions += [{"kind": "verified-state", "label": key, "evidence": value} for key, value in states.items()]
        before_layout = {"documentInstance": "synthetic-document-before", "windowInstance": "synthetic-window-before", "windowNumber": 21,
            "projectID": copied, "layout": "media", "sidebar": True, "inspector": False, "viewport": [960, 640],
            "timelineSHA256": "a" * 64, "widths": [310, 649], "autosaveName": "editor.media.preset",
            "savedFrames": json.dumps(["synthetic-first-frame", "synthetic-second-frame"]), "resizeStartWidth": 286,
            "splitWidth": 960, "dividerThickness": 1}
        reopened_layout = {**before_layout, "documentInstance": "synthetic-document-after", "windowInstance": "synthetic-window-after", "windowNumber": 22}
        reopened_layout.pop("resizeStartWidth")
        interactions += [
            {"kind": "verified-state", "label": "native-drag", "evidence": {"target": "editor.persisted-splitter", "from": [286.5, 300], "to": [310.5, 300], "window": 21}},
            {"kind": "verified-state", "label": "layout before close", "evidence": before_layout},
            {"kind": "verified-state", "label": "native-pointer", "evidence": {"target": "window.close", "window": 21}},
            {"kind": "pointer", "id": "home.project.actual-id"},
            {"kind": "verified-state", "label": "layout after reopen", "evidence": reopened_layout},
        ]
        interactions += dialogs[1:]
        # JSON-normalize the fixture so progress equality tests compare actual JSON types.
        interactions = json.loads(json.dumps(interactions))
        screenshots = [self.name + "-" + label + ".png" for label in sorted(CAPTURES)]
        for filename in screenshots:
            (self.output / filename).write_bytes(image)
        self.row = {**dict.fromkeys(ROOT_FLAGS, True), "event": "app-nle-owner", "scale": 1.5,
            "viewport": [960, 640], "homeViewport": [960, 646], "homeRequestedViewport": [960, 646],
            "homeRequestedFrame": [32, 60, 960, 678], "homeVisibleFrame": [0, 60, 1024, 678], "originalID": original, "copyID": copied,
            "timelineSHA256": "a" * 64, "mediaHashes": {"source-a": "b" * 64, "source-b": "c" * 64, "capture": image_sha},
            "editing": {**dict.fromkeys(EDIT_FLAGS, True), "sourceIDs": source_ids, "fps": 25, "insertFrames": 125,
                "overwriteFrames": 100, "timelineSHA256": "d" * 64, "typography": typography,
                "capture": {"sourceID": "source-a", "newAssetID": "capture", "frame": 50, "fps": 25,
                    "pixelsSHA256": "e" * 64, "file": "capture.png", "fileSHA256": image_sha}},
            "viewing": {**dict.fromkeys(VIEW_FLAGS, True), "nativeWorkspaces": ["media", "production", "postproduction", "export", "edit"], "nativeLayouts": ["default", "media", "vertical"], "unchangedTimelineSHA256": "a" * 64},
            "help": {**dict.fromkeys(HELP_FLAGS, True), "feedbackSubmissions": {"beforeOpen": 2, "afterClose": 2}},
            "reopenedLayout": reopened_layout,
            "portraitExport": {"file": "film.mp4", "sha256": movie_sha, "width": 720, "height": 1280, "fps": 30, "frames": 150, "qc": True},
            "screenshots": screenshots, "interactions": interactions, "progress": self.name + ".json"}
        self.add_reload_observation()
        self.persist(self.row)

    def write_dialog_report(self, sequence):
        report = self.output / "dialogs-appnle"
        report.mkdir(exist_ok=True)
        for stale in report.iterdir():
            stale.unlink()
        (report / "dialog-test-steps").write_text(str(len(sequence)))
        interactions = []
        for number, (action, kind) in enumerate(sequence, 1):
            prefix, window = "file-panel-" + str(number) + "-", 100 + number
            (report / (prefix + "visible.json")).write_text(json.dumps({"step": number, "pid": 4242, "window": window, "action": action}))
            if action != "save":
                key = "sentEscape" if action == "cancel" else "sentReturn"
                (report / (prefix + ("cancel-action.json" if action == "cancel" else "default-action.json"))).write_text(
                    json.dumps({"window": window, "visibleTargetWindows": [window, 7], key: True}))
            interactions.append({"kind": kind, "dialogTestStep": number, "externalInput": prefix + "input.json", "dismissedWindow": window})
        return interactions

    def persist(self, row):
        (self.output / row["progress"]).write_text(json.dumps(row))

    def test_complete_report_and_all_native_inputs(self):
        self.assertTrue(validate(self.row, self.output, 1.5))
        for index in range(len(self.row["interactions"])):
            changed = copy.deepcopy(self.row)
            changed["interactions"].pop(index)
            self.persist(changed)
            self.assertFalse(validate(changed, self.output, 1.5), index)
        self.persist(self.row)

    def test_home_keeps_the_widened_frame_it_fits_in(self):
        fitted, visible = [32, 60, 960, 678], [0, 60, 1024, 678]
        for home, requested, frame in (([760, 646], [960, 646], fitted), ([960, 600], [960, 646], fitted),
                                       ([760, 646], [760, 646], [132, 60, 760, 678]), ([960, 752], [960, 752], [32, -14, 960, 784]),
                                       ([960, 300], [960, 300], [32, 406, 960, 332]), ([960, 646], [960, 646], [32, 40, 960, 678]),
                                       ([960, 646], [960], fitted), ([960, 646], [960, 646], [32, 60, 960])):
            changed = copy.deepcopy(self.row)
            changed["homeViewport"], changed["homeRequestedViewport"], changed["homeRequestedFrame"] = home, requested, frame
            self.persist(changed)
            self.assertFalse(validate(changed, self.output, 1.5), (home, requested, frame))
        for key in ("homeRequestedViewport", "homeRequestedFrame", "homeVisibleFrame"):
            changed = copy.deepcopy(self.row)
            changed.pop(key)
            self.persist(changed)
            self.assertFalse(validate(changed, self.output, 1.5), key)
        changed = copy.deepcopy(self.row)
        changed["homeViewport"] = changed["homeRequestedViewport"] = [960, 716]
        changed["homeRequestedFrame"], changed["homeVisibleFrame"] = [240, 127, 960, 748], [0, 0, 1440, 875]
        self.persist(changed)
        self.assertTrue(validate(changed, self.output, 1.5))
        self.persist(self.row)

    def test_each_independent_owner_obligation_is_required(self):
        for path, flags in (((), ROOT_FLAGS), (("editing",), EDIT_FLAGS), (("viewing",), VIEW_FLAGS), (("help",), HELP_FLAGS)):
            for flag in flags:
                changed = copy.deepcopy(self.row)
                target = changed
                for key in path:
                    target = target[key]
                target[flag] = False
                self.persist(changed)
                self.assertFalse(validate(changed, self.output, 1.5), (path, flag))

    def test_closing_feedback_requires_no_new_submission(self):
        for submissions in ({"beforeOpen": 2, "afterClose": 3}, {"beforeOpen": 2}, {"beforeOpen": 2, "afterClose": "2"},
                            {"beforeOpen": True, "afterClose": True}, {"beforeOpen": -1, "afterClose": -1}):
            changed = copy.deepcopy(self.row)
            changed["help"]["feedbackSubmissions"] = submissions
            self.persist(changed)
            self.assertFalse(validate(changed, self.output, 1.5), submissions)
        changed = copy.deepcopy(self.row)
        del changed["help"]["feedbackSubmissions"]
        self.persist(changed)
        self.assertFalse(validate(changed, self.output, 1.5))
        self.persist(self.row)

    def test_each_observed_native_state_flag_is_required(self):
        for label, key in (("native-viewer-wheel", "timelineUnchanged"), ("native-pan-overlay-isolation", "transformDragged"),
                           ("native-pan-overlay-isolation", "cropDragged"), ("native-pan-overlay-isolation", "exactUndo"),
                           ("native-track-controls", "visibility"), ("native-track-controls", "mute"),
                           ("native-track-controls", "syncLock"), ("native-track-controls", "exactUndoRedo"),
                           ("native-project-persistence", "originalPreserved"), ("native-project-persistence", "copyReadbackEqual"),
                           ("native-project-persistence", "removedRecentFilePreserved"), ("native-project-persistence", "confirmedCopyInTrash"),
                           ("text-versus-timeline-clipboard", "textUndoIsolated"), ("text-versus-timeline-clipboard", "cutUndoRedo"),
                           ("text-versus-timeline-clipboard", "pastePreservedSourceAndLink"), ("finder-project-selection", "exactSelectedURL")):
            changed = copy.deepcopy(self.row)
            next(item for item in changed["interactions"] if item.get("label") == label)["evidence"][key] = False
            self.persist(changed)
            self.assertFalse(validate(changed, self.output, 1.5), (label, key))
        for path in (("portraitExport", "qc"), ("editing", "typography", "ownsEditor")):
            changed = copy.deepcopy(self.row)
            target = changed
            for key in path[:-1]:
                target = target[key]
            target[path[-1]] = False
            self.persist(changed)
            self.assertFalse(validate(changed, self.output, 1.5), path)
        self.persist(self.row)

    def test_wrong_identity_clock_pan_or_capture_is_rejected(self):
        for path, value in (
            (("copyID",), self.row["originalID"]), (("viewport",), [1000, 800]),
            (("portraitExport", "frames"), 149), (("portraitExport", "fps"), 25),
            (("editing", "capture", "newAssetID"), "source-a"), (("editing", "capture", "frame"), 49),
            (("editing", "overwriteFrames"), 125), (("viewing", "unchangedTimelineSHA256"), "0" * 64),
        ):
            changed = copy.deepcopy(self.row)
            target = changed
            for key in path[:-1]:
                target = target[key]
            target[path[-1]] = value
            self.persist(changed)
            self.assertFalse(validate(changed, self.output, 1.5), path)
        changed = copy.deepcopy(self.row)
        wheel = next(item["evidence"] for item in changed["interactions"] if item.get("label") == "native-viewer-wheel")
        wheel["pannedOffset"] = wheel["anchoredOffset"]
        self.persist(changed)
        self.assertFalse(validate(changed, self.output, 1.5))

    def test_measured_typography_is_independent_of_backing_pixels(self):
        for key, value in (("effectiveScale", 1), ("ownerFontPointSize", 13), ("editorFontPointSize", 13),
                           ("ownsEditor", False), ("viewport", [1440, 960]), ("backingScale", 0)):
            changed = copy.deepcopy(self.row)
            changed["editing"]["typography"][key] = value
            next(item for item in changed["interactions"] if item.get("label") == "native-interface-typography")["evidence"] = changed["editing"]["typography"]
            self.persist(changed)
            self.assertFalse(validate(changed, self.output, 1.5), key)
        changed = copy.deepcopy(self.row)
        changed["editing"]["typography"]["backingScale"] = 1
        next(item for item in changed["interactions"] if item.get("label") == "native-interface-typography")["evidence"] = changed["editing"]["typography"]
        self.persist(changed)
        self.assertTrue(validate(changed, self.output, 1.5))

    def test_reopen_requires_new_document_and_actual_saved_layout(self):
        for key, value in (("documentInstance", "synthetic-document-before"), ("windowInstance", "synthetic-window-before"),
                           ("widths", [286, 673]), ("inspector", True), ("layout", "default"),
                           ("projectID", self.row["originalID"]), ("savedFrames", ["other", "frames"])):
            changed = copy.deepcopy(self.row)
            changed["reopenedLayout"][key] = value
            next(item for item in changed["interactions"] if item.get("label") == "layout after reopen")["evidence"] = changed["reopenedLayout"]
            self.persist(changed)
            self.assertFalse(validate(changed, self.output, 1.5), key)
        changed = copy.deepcopy(self.row)
        close = next(item for item in changed["interactions"] if item.get("label") == "native-pointer")
        close["evidence"]["window"] = 999
        self.persist(changed)
        self.assertFalse(validate(changed, self.output, 1.5))
        changed = copy.deepcopy(self.row)
        changed["interactions"] = [item for item in changed["interactions"] if item.get("label") != "native-pointer"]
        self.persist(changed)
        self.assertFalse(validate(changed, self.output, 1.5))

    def test_persisted_divider_accepts_either_drag_direction_but_requires_movement(self):
        changed = copy.deepcopy(self.row)
        before = next(item["evidence"] for item in changed["interactions"] if item.get("label") == "layout before close")
        before["resizeStartWidth"] = before["widths"][0] + 24
        drag = next(item["evidence"] for item in changed["interactions"] if item.get("label") == "native-drag" and item["evidence"].get("target") == "editor.persisted-splitter")
        drag["from"][0] = before["resizeStartWidth"] + before["dividerThickness"] / 2
        drag["to"][0] = before["widths"][0] + before["dividerThickness"] / 2
        self.persist(changed)
        self.assertTrue(validate(changed, self.output, 1.5))
        before["resizeStartWidth"] = before["widths"][0]
        drag["from"][0] = before["resizeStartWidth"] + before["dividerThickness"] / 2
        self.persist(changed)
        self.assertFalse(validate(changed, self.output, 1.5))

    def test_divider_event_and_actual_geometry_are_independently_required(self):
        for defect in ("vertical", "foreign-window", "wrong-start", "wrong-end", "missing-drag", "width-change-too-small", "boolean-width", "default-width", "other-json-frames"):
            changed = copy.deepcopy(self.row)
            before = next(item["evidence"] for item in changed["interactions"] if item.get("label") == "layout before close")
            drag = next(item["evidence"] for item in changed["interactions"] if item.get("label") == "native-drag" and item["evidence"].get("target") == "editor.persisted-splitter")
            if defect == "vertical": drag["to"] = [drag["from"][0], drag["from"][1] + 24]
            elif defect == "foreign-window": drag["window"] = 999
            elif defect == "wrong-start": drag["from"][0] -= 12
            elif defect == "wrong-end": drag["to"][0] += 12
            elif defect == "missing-drag": changed["interactions"] = [item for item in changed["interactions"] if item.get("evidence") is not drag]
            elif defect == "width-change-too-small":
                before["resizeStartWidth"] = before["widths"][0] - 7
                drag["from"][0] = before["resizeStartWidth"] + before["dividerThickness"] / 2 - 2
                drag["to"][0] = before["widths"][0] + before["dividerThickness"] / 2 + 2
            elif defect == "boolean-width": before["resizeStartWidth"] = True
            elif defect == "other-json-frames": before["savedFrames"] = json.dumps(["different-valid-frame"])
            else:
                before["resizeStartWidth"] = 264
                before["widths"] = [288, 671]
                changed["reopenedLayout"]["widths"] = [288, 671]
                next(item["evidence"] for item in changed["interactions"] if item.get("label") == "layout after reopen")["widths"] = [288, 671]
                drag["from"][0] = 264.5
                drag["to"][0] = 288.5
            self.persist(changed)
            self.assertFalse(validate(changed, self.output, 1.5), defect)

    def test_new_cancel_is_the_first_supervised_dialog_step(self):
        dialogs = [item for item in self.row["interactions"] if "dialogTestStep" in item]
        self.assertEqual([item["kind"] for item in dialogs], [kind for _, kind in DIALOGS])
        changed = copy.deepcopy(self.row)
        legacy = self.write_dialog_report(DIALOGS[1:])
        changed["interactions"] = [item for item in changed["interactions"] if "dialogTestStep" not in item] + legacy
        self.persist(changed)
        self.assertFalse(validate(changed, self.output, 1.5))
        self.write_dialog_report(DIALOGS)
        self.persist(self.row)
        self.assertTrue(validate(self.row, self.output, 1.5))
        changed = copy.deepcopy(self.row)
        cancel = next(item for item in changed["interactions"] if item.get("dialogTestStep") == 1)
        changed["interactions"].remove(cancel)
        home = next(index for index, item in enumerate(changed["interactions"]) if item.get("id") == "home.new")
        changed["interactions"].insert(home + 1, cancel)
        self.persist(changed)
        self.assertFalse(validate(changed, self.output, 1.5))
        self.persist(self.row)

    def test_dialog_report_must_prove_each_external_action(self):
        report = self.output / "dialogs-appnle"
        for name, edit in (("dialog-test-steps", lambda _: "8"),
                           ("file-panel-1-visible.json", lambda text: text.replace('"cancel"', '"save"')),
                           ("file-panel-1-cancel-action.json", lambda text: text.replace('"sentEscape": true', '"sentEscape": false')),
                           ("file-panel-1-cancel-action.json", lambda text: text.replace('[101, 7]', '[7, 101]')),
                           ("file-panel-3-default-action.json", lambda text: text.replace('"sentReturn": true', '"sentReturn": false')),
                           ("file-panel-5-visible.json", lambda text: text.replace('4242', '4243'))):
            original = (report / name).read_text()
            changed = edit(original)
            self.assertNotEqual(changed, original, name)
            (report / name).write_text(changed)
            self.assertFalse(validate(self.row, self.output, 1.5), name)
            (report / name).write_text(original)
        self.assertTrue(validate(self.row, self.output, 1.5))
        (report / "file-panel-1-cancel-action.json").unlink()
        self.assertFalse(validate(self.row, self.output, 1.5))

    def test_independent_artifact_tampering_and_missing_completion(self):
        complete = {"event": "completed", "case": "appnle", "scale": 1.5}
        self.assertTrue(app_nle_owner_evidence([self.row, complete], self.output, 1.5)[0])
        self.assertFalse(app_nle_owner_evidence([self.row], self.output, 1.5)[0])
        self.assertFalse(app_nle_owner_evidence([self.row, complete, {"event": "failed"}], self.output, 1.5)[0])
        movie = self.output / self.name / "film.mp4"
        movie.write_bytes(b"changed-output")
        self.assertFalse(validate(self.row, self.output, 1.5))

    def test_progress_failure_and_screenshot_substitution(self):
        changed = copy.deepcopy(self.row)
        changed["failure"] = "native window failed"
        self.persist(changed)
        self.assertFalse(validate(self.row, self.output, 1.5))
        self.persist(self.row)
        screenshot = self.output / self.row["screenshots"][0]
        screenshot.write_bytes(b"not a screenshot")
        self.assertFalse(validate(self.row, self.output, 1.5))


    def add_reload_observation(self):
        directory = self.output / self.name
        original, recovery = directory / "Original portrait.ngv", directory / "Reload recovery.ngv"
        original.mkdir(); recovery.mkdir()
        identity = "30000000-0000-4000-8000-000000000001"
        for package in (original, recovery):
            (package / "project.json").write_text(json.dumps({"width": 720, "height": 1280, "fps": 30, "tracks": []}))
            (package / "media.json").write_text(json.dumps({"version": 7, "entries": []}))
            (package / "ngv.json").write_text(json.dumps({"id": identity if package == recovery else self.row["originalID"]}))
        value = {"projectID": identity, "package": recovery.name,
            "packageHashes": {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in recovery.iterdir()},
            "oldGeneration": "40000000-0000-4000-8000-000000000001", "newGeneration": "40000000-0000-4000-8000-000000000002",
            "reloadAttempts": 2, "pausedTexts": ["Saved project could not be loaded",
                "Editing and saving are paused to protect your saved project. Retry reload, or close and reopen this project."],
            "blockedNativeKeys": ["s", "z", "Z", "i", "e"], "savedBytesPreserved": True, "realRetryRestoredSavedState": True,
            "faultInjection": "The first installed working-copy timeline is deliberately unreadable; the saved package stays intact."}
        value["packageHashesAfterRetry"] = dict(value["packageHashes"])
        self.row["reload"] = value
        for code, text in ((1, "s"), (6, "z"), (6, "Z"), (34, "i"), (14, "e")):
            self.row["interactions"].append({"kind": "verified-state", "label": "paused native command delivered",
                "evidence": {"code": code, "characters": text, "modifiers": (1 << 20) | ((1 << 17) if text == "Z" else 0)}})
        self.row["interactions"].append({"kind": "verified-state", "label": "persistent failed reload and native Retry", "evidence": value})

    def test_persistent_reload_requires_retry_commands_and_saved_bytes(self):
        for key, value in (("reloadAttempts", 1), ("realRetryRestoredSavedState", False), ("savedBytesPreserved", False),
                           ("packageHashesAfterRetry", {"project.json": "0" * 64}),
                           ("blockedNativeKeys", ["s"]), ("pausedTexts", [])):
            changed = copy.deepcopy(self.row)
            changed["reload"][key] = value
            for item in changed["interactions"]:
                if item.get("label") == "persistent failed reload and native Retry":
                    item["evidence"] = changed["reload"]
            self.persist(changed)
            self.assertFalse(validate(changed, self.output, 1.5), key)
        self.persist(self.row)
        (self.output / self.name / "Reload recovery.ngv" / "project.json").write_bytes(b"saved bytes changed")
        self.assertFalse(validate(self.row, self.output, 1.5))
