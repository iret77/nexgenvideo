"""Negative qualification fixtures; these files do not claim a native owner run."""
import copy
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest
import zipfile
from unittest.mock import patch

import workspace_native_ci as ci
from test_pinned_download import Response
from workspace_native_case import validate_processes
from workspace_native_evidence import validate_case
from workspace_ui_acceptance import ALL_CASES, LONG_CASES


class NativeQualificationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.identity = {'sourceSHA': 'a' * 40, 'archiveSHA256': 'b' * 64, 'validatorSHA256': 'c' * 64}
        self.identity_file = self.root / 'identity.json'; self.identity_file.write_text(json.dumps(self.identity))
        self.environment = patch.dict(os.environ, {'GITHUB_RUN_ID': '77', 'GITHUB_RUN_ATTEMPT': '2'})
        self.environment.start()

    def tearDown(self):
        self.environment.stop(); self.temp.cleanup()

    def storyboard_fixture(self):
        from test_workspace_ui_film_review import ActivityEvidenceTests, FilmReviewEvidenceTests
        activity = ActivityEvidenceTests()
        activity.setUp()
        self.addCleanup(activity.doCleanups)
        for image in activity.output.iterdir():
            (self.root / image.name).write_bytes(b"\x89PNG\r\n\x1a\n" + b"fixture" * 200)
        production = {"event": "production-workbench", **FilmReviewEvidenceTests.current_workbench()}
        production["storyboardCards"] = [
            {"shotID": shot, "stepID": step, "subject": subject, "screenshot": f"card-{index}-slice-1.png", "coveredFraction": 1.0,
             "cardBound": True, "headerVisible": True, "renderedDescription": True, "rawFieldsAbsent": True,
             "sketchThumbnailsShown": True, "framingRendered": True, "momentIntentRendered": True, "slicesHaveText": True,
             "fitsBoard": False, "slices": [
                 {"frame": {"x": 0, "y": -top, "width": 600, "height": 948},
                  "visibleFrame": {"x": 0, "y": 0, "width": 600, "height": 500},
                  "cardInterval": {"start": top, "end": top + 500 if part == 1 else 948},
                  "screenshot": f"card-{index}-slice-{part}.png"}
                 for part, top in ((1, 0), (2, 448))]}
            for index, (shot, step, subject) in enumerate([
                ("shot-first", "step-event-red", "A red circle crosses a pale wall."),
                ("shot-second", "step-event-blue", "A blue square fills the blank frame.")])]
        review = {"event": "storyboard-review", "cardDestination": "Storyboard", "pipelineDestination": "Storyboard",
            "productionContract": "core.production.v2",
            "screenshots": ["review.png", "decline.png"], **dict.fromkeys(("openedTabWithoutModal", "tabRoundTrip",
                "pipelineActionSameTarget", "approvalControlsUsable", "approvalReadyForRequestedRevision",
                "shownBytesMatchApproval", "changeMarked", "declinedFromStoryboard", "gatesUnchanged",
                "savedProjectUnchanged"), True),
            "approvalSHA256": "1" * 64, "requestedStoryboardSHA256": "1" * 64,
            "requestedFingerprint": "6" * 64, "shownFingerprint": "6" * 64, "pipelineShownFingerprint": "6" * 64,
            "revisedStoryboardSHA256": "2" * 64, "revisedFingerprint": "7" * 64, "changedShownFingerprint": "7" * 64,
            "gatesSHA256Before": "3" * 64, "gatesSHA256After": "3" * 64,
            "projectSHA256Before": "4" * 64, "projectSHA256After": "4" * 64}
        utility = {"event": "agent-activity", "screenshots": ["agent1.png", "agent2.png", "agent3.png"]}
        for name in (production["screenshots"] + review["screenshots"] + utility["screenshots"]
                     + [item["screenshot"] for card in production["storyboardCards"] for item in card["slices"]]):
            (self.root / name).write_bytes(b"\x89PNG\r\n\x1a\n" + b"fixture" * 200)
        history = self.history_fixture()
        return [review, production, utility, activity.row, history, {"event": "completed", "case": "storyboard", "scale": 1.5}]

    def history_fixture(self):
        from production_structure_fixture import prepare
        directory = self.root / "production-activity-history-150"
        directory.mkdir(exist_ok=True)
        sample = prepare(self.root, 1.5)
        sessions = [json.loads(path.read_bytes()) for path in (sample / "chat").glob("*.json")]
        short = min(sessions, key=lambda session: len(session["messages"]))
        short_clicks = ["agent.decision.words." + message["id"].upper() for message in short["messages"]
                        if (message.get("userPresentation") or {}).get("typedText")]
        stored_words_id, = [message["id"].upper() for session in sessions for message in session["messages"]
                            if (message.get("userPresentation") or {}).get("typedText") == "Seedance oder Minimax H3?"]
        words_id = "00000000-0000-0000-0000-000000000001"
        audio_id = "00000000-0000-0000-0000-000000000002"
        def choice(label, typed=None, phase=None):
            return {"role": "user", "blocks": [], "id": words_id if typed else "unused",
                    "userPresentation": {"choiceRecord": {"phase": phase, "selections": [{"label": label}]}, "typedText": typed}}
        def summary(title, states):
            facts = [{"kind": "tempo" if index == 0 and title == "Audio analysis interpreted" else "note", "state": state}
                     for index, state in enumerate(states)]
            return {"role": "assistant", "blocks": [{"kind": "toolUse", "name": "show_result_summary",
                    "input": json.dumps({"title": title, "facts": facts})}]}
        messages = [choice("Task"), choice("Task", typed="Seedance oder Minimax H3?"), choice("Reference"),
                    {"role": "user", "blocks": [], "userPresentation": {"workflowRecord": {"outcome": "attached"}}},
                    choice("Video model", phase="brief"), summary("Project Init ready", ["ok", "ok"]),
                    summary("Audio analysis interpreted", ["ok", "ok", "attention", "attention", "info"])]
        messages[-1]["id"] = audio_id
        messages[-1]["blocks"][0]["id"] = "recorded-analysis"
        (directory / "synthetic-session.json").write_text(json.dumps({"messages": messages}))
        transcript = [{"blocks": [{"kind": "toolResult", "toolUseId": id_, "isError": failed}]}
                      for id_, failed in [("rejected-treatment", True), ("retried-treatment", False)]]
        (directory / "actual-transcript.json").write_text(json.dumps(transcript))
        images = ["fixture-" + name + ".png" for name in ("retained-reply-during-retry-960", "focused-diagnostics-960", "phase-decisions-960",
                  "earlier-session-words", "stored-session-direction", "stored-session-diagnostics",
                  "stored-earlier-session", "stored-treatment-v1-summary", "stored-treatment-v1-coda",
                  "stored-treatment-v2-summary", "stored-treatment-v2-coda")]
        for image in images:
            (directory / image).write_bytes(b"\x89PNG\r\n\x1a\n" + b"fixture" * 200)
        draft = "Keep the camera direction."
        reply = [
            {"kind": "pointer", "id": "agent.composer.input"},
            {"kind": "text", "field": {"id": "agent.composer.input", "actual": draft, "editorText": draft}},
            {"kind": "verified-state", "label": "reply during Treatment", "evidence": {
                "draft": draft, "input": draft, "target": audio_id, "title": "Reply to Audio analysis interpreted",
                "sendEnabled": False, "reason": "Wait for the current task to finish before sending this reply."}},
            {"kind": "visible-group", "ids": ["agent.composer.input", "agent.composer.send", "agent.reply.blocker"]},
        ]
        progress = {"screenshots": images, "interactions": reply + [{"kind": "pointer", "id": id_} for id_ in (
            "agent.decisions.phase.brief", "agent.diagnostics.copy", "agent.decision.words." + words_id,
            "agent.decision.words." + stored_words_id, "agent.history.select." + short["id"].upper(), *short_clicks,
            "treatment.full", "treatment.full")]}
        (directory / "production-activity-history.json").write_text(json.dumps(progress))
        return {"event": "production-activity-history", "viewport": "960pt", "scale": 1.5}

    def test_storyboard_requires_the_visible_blocked_reply_to_the_recorded_result(self):
        rows = self.storyboard_fixture()
        path = self.root / "production-activity-history-150/production-activity-history.json"
        original = json.loads(path.read_text())
        for defect in ("target", "editor", "draft", "missing-send", "enabled", "reason", "clipped", "screenshot", "reply-button"):
            altered = copy.deepcopy(original)
            actions = altered["interactions"]
            state = actions[2]["evidence"]
            if defect == "target": state["target"] = "00000000-0000-0000-0000-000000000001"
            elif defect == "editor": actions[1]["field"]["editorText"] = ""
            elif defect == "draft": state["draft"] = ""
            elif defect == "missing-send": del state["sendEnabled"]
            elif defect == "enabled": state["sendEnabled"] = True
            elif defect == "reason": state["reason"] = ""
            elif defect == "clipped": actions[3]["ids"].pop()
            elif defect == "screenshot": altered["screenshots"].pop(0)
            elif defect == "reply-button": actions.insert(0, {"kind": "pointer", "id": "agent.transcript.reply"})
            path.write_text(json.dumps(altered))
            with self.subTest(defect=defect):
                self.assertFalse(validate_case("storyboard", rows, self.root, 1.5)[0])

    def test_storyboard_requires_the_stored_decision_and_both_audio_warnings(self):
        rows = self.storyboard_fixture()
        session = self.root / "production-activity-history-150/synthetic-session.json"
        original = json.loads(session.read_text())
        for defect in ("typed direction dropped", "warning no longer recorded"):
            changed = copy.deepcopy(original)
            if defect == "typed direction dropped":
                changed["messages"][1]["userPresentation"]["typedText"] = None
            else:
                summary = changed["messages"][-1]["blocks"][0]
                data = json.loads(summary["input"])
                data["facts"][2]["state"] = "info"
                summary["input"] = json.dumps(data)
            session.write_text(json.dumps(changed))
            with self.subTest(defect=defect):
                self.assertFalse(validate_case("storyboard", rows, self.root, 1.5)[0])

    def test_storyboard_requires_the_second_archived_treatment_review(self):
        rows = self.storyboard_fixture()
        plan = self.root / "production-activity-history-150/structure-sample/treatment/causality/v2.v2.json"
        changed = json.loads(plan.read_bytes())
        for check in changed["changeReview"]["checks"]:
            check["verdict"] = "satisfied"
        plan.write_text(json.dumps(changed))
        self.assertFalse(validate_case("storyboard", rows, self.root, 1.5)[0])

    def test_storyboard_join_requires_both_readable_current_shot_cards(self):
        rows = self.storyboard_fixture()
        valid, images = validate_case("storyboard", rows, self.root, 1.5)
        self.assertTrue(valid)
        self.assertEqual(len(rows[1]["shotInspectorSelections"]), 2)
        self.assertTrue({"card-0-slice-1.png", "card-0-slice-2.png", "card-1-slice-1.png", "card-1-slice-2.png"} <= set(images))
        for defect in ("missing", "duplicate", "foreign", "subject", "step", "unbound", "header", "fraction",
                       "description", "raw", "shared-image", "thumbnails", "no-slices", "shared-slice", "slice-image",
                       "framing", "intent", "slice-text", "gap", "no-interval", "short-cover", "single-slice", "height-change"):
            changed = copy.deepcopy(rows)
            cards = changed[1]["storyboardCards"]
            if defect == "missing": cards.pop(1)
            elif defect == "duplicate": cards[1] = copy.deepcopy(cards[0])
            elif defect == "foreign": cards[1]["shotID"] = "chorus1.01"
            elif defect == "subject": cards[1]["subject"] = "Another shot."
            elif defect == "step": cards[1]["stepID"] = "step-event-red"
            elif defect == "fraction": cards[1]["coveredFraction"] = 0.999
            elif defect == "shared-image": cards[1]["screenshot"] = cards[0]["screenshot"]
            elif defect == "thumbnails": cards[1].pop("sketchThumbnailsShown")
            elif defect == "no-slices": cards[1]["slices"] = []
            elif defect == "shared-slice": cards[1]["slices"][1]["screenshot"] = cards[0]["slices"][1]["screenshot"]
            elif defect == "slice-image": cards[1]["slices"][1]["screenshot"] = "unavailable-slice.png"
            elif defect == "gap": cards[1]["slices"][1]["cardInterval"]["start"] = 520
            elif defect == "no-interval": cards[1]["slices"][1].pop("cardInterval")
            elif defect == "short-cover": cards[1]["slices"][1]["cardInterval"]["end"] = 900
            elif defect == "single-slice":
                cards[1]["slices"] = [cards[1]["slices"][0]]
                cards[1]["slices"][0]["cardInterval"]["end"] = 948
            elif defect == "height-change": cards[1]["slices"][1]["frame"]["height"] = 960
            else: cards[1][{"unbound": "cardBound", "header": "headerVisible", "description": "renderedDescription",
                            "raw": "rawFieldsAbsent", "framing": "framingRendered", "intent": "momentIntentRendered",
                            "slice-text": "slicesHaveText"}[defect]] = False
            with self.subTest(defect=defect):
                self.assertFalse(validate_case("storyboard", changed, self.root, 1.5)[0])

    def test_storyboard_join_preserves_original_native_activity_images_and_success_requirements(self):
        rows = self.storyboard_fixture()
        for defect in ("missing-workbench", "missing-activity", "failed-native", "missing-image", "corrupt-image",
                       "wrong-scale", "missing-inspector", "changed-gates", "shown-other-bytes", "pipeline-other-bytes",
                       "revision-not-shown", "unrevised", "unrevised-file", "approval-other-file", "approval-not-ready",
                       "legacy-contract", "workflow-hidden", "gates-bytes-changed", "project-bytes-changed",
                       "missing-utility-image"):
            changed = copy.deepcopy(rows)
            if defect == "missing-workbench": changed.pop(1)
            elif defect == "missing-activity": changed.pop(3)
            elif defect == "failed-native": changed.append({"event": "failed"})
            elif defect in {"missing-image", "corrupt-image"}:
                changed[1]["storyboardCards"][1]["screenshot"] = "unavailable.png"
                if defect == "corrupt-image": (self.root / "unavailable.png").write_bytes(b"invalid" * 200)
            elif defect == "wrong-scale": changed[-1]["scale"] = 1
            elif defect == "missing-inspector": changed[1]["shotInspectorSelections"].pop()
            elif defect == "shown-other-bytes": changed[0]["shownFingerprint"] = "5" * 64
            elif defect == "pipeline-other-bytes": changed[0]["pipelineShownFingerprint"] = "5" * 64
            elif defect == "revision-not-shown": changed[0]["changedShownFingerprint"] = "6" * 64
            elif defect == "unrevised": changed[0]["revisedFingerprint"] = changed[0]["changedShownFingerprint"] = "6" * 64
            elif defect == "unrevised-file": changed[0]["revisedStoryboardSHA256"] = "1" * 64
            elif defect == "approval-other-file": changed[0]["requestedStoryboardSHA256"] = "5" * 64
            elif defect == "approval-not-ready": changed[0]["approvalReadyForRequestedRevision"] = False
            elif defect == "legacy-contract": changed[0]["productionContract"] = ""
            elif defect == "workflow-hidden": changed[1]["productionScreens"][1]["workflowSidebarShown"] = False
            elif defect == "gates-bytes-changed": changed[0]["gatesSHA256After"] = "5" * 64
            elif defect == "project-bytes-changed": changed[0]["projectSHA256After"] = "5" * 64
            elif defect == "missing-utility-image": changed[2]["screenshots"].pop()
            else: changed[0]["gatesUnchanged"] = False
            with self.subTest(defect=defect):
                self.assertFalse(validate_case("storyboard", changed, self.root, 1.5)[0])

    def source_proof(self):
        from test_verified_pr_source_checks import fixtures, MERGE, TREE
        from verified_pr_source_checks import CHECKS, test_completion
        run, jobs, receipt, pr, commit, artifact, raw, log = fixtures(2)
        record = {'schema': 'core-pr-source-composition/v1', 'sourceSHA': MERGE, 'runID': '77', 'attempt': '1',
            'originalRun': run, 'originalJobs': jobs, 'originalArtifact': artifact, 'originalReceipt': receipt,
            'originalCheckoutCommit': commit, 'originalPR': pr, 'originalResult': test_completion(log),
            'originalLogSHA256': hashlib.sha256(log).hexdigest(), 'reusedSteps': list(CHECKS),
            'originalStepProof': 'rest-job-steps'}
        directory = self.root / 'source'; directory.mkdir()
        (directory / 'receipt.json').write_text(json.dumps(record, indent=2) + '\n')
        (directory / 'original-proof.zip').write_bytes(raw)
        (directory / 'original-job.log').write_bytes(log)
        return directory, record, MERGE, TREE

    def retained_identity(self):
        harness = 'c' * 40
        value = {**self.identity, 'schema': 'nexgenvideo/native-input/2', 'sourceSHA': 'e' * 40,
            'harnessSourceSHA': harness, 'runtimeRunID': 12, 'runtimeArtifactID': 34,
            'runtimeArtifactDigest': 'sha256:' + 'b' * 64,
            'sourceComposition': {'receiptSHA256': 'd' * 64,
                'composition': {'schema': 'core-pr-source-composition/v1', 'sourceSHA': harness}}}
        value['retainedRelease'] = {'productSourceSHA': value['sourceSHA'], 'harnessSourceSHA': harness,
            'producerRunID': 12, 'runtimeArtifactID': 34, 'runtimeArtifactDigest': value['runtimeArtifactDigest']}
        return value

    def test_retained_inputs_require_complete_release_source_and_no_unit_filter(self):
        valid = ['workspace-ui-app', '12', 'e' * 40, '100', '']
        ci.validate_inputs(*valid)
        ci.validate_inputs('', '', '', '', '')
        ci.validate_inputs('', '12', '', '100', '')
        for index, replacement in [(0, ''), (0, 'NexGenVideo-app'), (1, ''), (1, '0'),
                                   (2, 'not-a-commit'), (3, ''), (3, '0'), (4, 'NativeSegment')]:
            changed = valid.copy(); changed[index] = replacement
            with self.subTest(index=index, replacement=replacement), self.assertRaises(ValueError):
                ci.validate_inputs(*changed)

    def test_source_composition_rejects_substituted_receipt_tree_log_and_execution(self):
        directory, record, harness, tree = self.source_proof()
        environment = {'GITHUB_SHA': harness, 'GITHUB_REF_NAME': 'rc'}
        with patch.dict(os.environ, environment), patch.object(ci.subprocess, 'check_output', side_effect=[harness + '\n', tree + '\n']):
            result = ci.source_composition(directory, ci.sha(directory / 'receipt.json'), 100)
        self.assertEqual(result['composition'], record)
        for change in ({'sourceSHA': 'f' * 40}, {'runID': '78'}, {'attempt': '3'}, {'reusedSteps': []},
                       {'originalLogSHA256': '0' * 64}, {'originalReceipt': {}},
                       {'originalPR': {**record['originalPR'], 'merge_commit_sha': 'f' * 40}}):
            (directory / 'receipt.json').write_text(json.dumps({**record, **change}))
            with self.subTest(change=change), patch.dict(os.environ, environment), \
                 patch.object(ci.subprocess, 'check_output', side_effect=[harness + '\n', tree + '\n']), self.assertRaises(ValueError):
                ci.source_composition(directory, ci.sha(directory / 'receipt.json'), 100)
        (directory / 'receipt.json').write_text(json.dumps(record))
        with patch.dict(os.environ, environment), self.assertRaisesRegex(ValueError, 'composition changed'):
            ci.source_composition(directory, '0' * 64, 100)

    def test_retained_resolver_binds_exact_release_product_and_original_attempt(self):
        from test_diagnostic_acceptance import SignedBpyCandidateTests
        producer = SignedBpyCandidateTests(); producer.setUp()
        producer.artifact['name'] = 'workspace-ui-app'
        producer.jobs['jobs'][0]['labels'] = ['macrunner']
        producer.jobs['jobs'][0]['id'] = 56
        directory, record, harness, tree = self.source_proof()
        path = '.github/workflows/workspace-ui-acceptance.yml'
        environment = {'GITHUB_SHA': harness, 'GITHUB_REF_NAME': 'rc'}
        for changed in (path, 'Sources/NexGenVideo/App/NexGenVideoApp.swift'):
            with self.subTest(changed=changed), patch.dict(os.environ, environment), \
                 patch.object(ci, 'api', side_effect=[producer.run, producer.artifact, producer.jobs]), \
                 patch.object(ci.subprocess, 'run') as git_run, \
                 patch.object(ci.subprocess, 'check_output', side_effect=[harness + '\n', tree + '\n', (changed + '\0').encode()]), \
                 patch.object(ci, 'outputs'):
                if changed != path:
                    with self.assertRaises(ValueError):
                        ci.resolve(12, 'workspace-ui-app', 34, self.identity_file, product_source=producer.source,
                            proof_directory=directory, proof_sha=ci.sha(directory / 'receipt.json'), source_run=100, source_artifact=600)
                else:
                    ci.resolve(12, 'workspace-ui-app', 34, self.identity_file, product_source=producer.source,
                        proof_directory=directory, proof_sha=ci.sha(directory / 'receipt.json'), source_run=100, source_artifact=600)
                    identity = json.loads(self.identity_file.read_text())
                    self.assertEqual((identity['sourceSHA'], identity['harnessSourceSHA']), (producer.source, harness))
                    self.assertEqual(identity['retainedRelease']['producerAttempt'], 2)
                    self.assertEqual(identity['retainedRelease']['producerJobID'], 56)
                    self.assertEqual(identity['sourceComposition']['composition'], record)
                    self.assertEqual(identity['sourceComposition']['artifactID'], 600)
                    self.assertEqual(ci.execution_source(identity), harness)
                    self.assertEqual(git_run.call_args_list[0].args[0], ['git', 'merge-base', '--is-ancestor', producer.source, 'HEAD'])
        with patch.dict(os.environ, environment), self.assertRaises(ValueError):
            ci.resolve(12, 'workspace-ui-app', 34, self.identity_file, product_source=producer.source)
        for position in (0, 1):
            failures = [None, None]
            failures[position] = subprocess.CalledProcessError(1, 'git')
            with self.subTest(git_failure=position), patch.dict(os.environ, environment), \
                 patch.object(ci, 'api', side_effect=[producer.run, producer.artifact]), \
                 patch.object(ci.subprocess, 'check_output', side_effect=[harness + '\n', tree + '\n']), \
                 patch.object(ci.subprocess, 'run', side_effect=failures), self.assertRaises(subprocess.CalledProcessError):
                ci.resolve(12, 'workspace-ui-app', 34, self.identity_file, product_source=producer.source,
                    proof_directory=directory, proof_sha=ci.sha(directory / 'receipt.json'), source_run=100, source_artifact=600)

    def runtime_directory(self, identity):
        runtime = self.root / 'runtime'; runtime.mkdir()
        archive = runtime / 'workspace-ui.tar.gz'; archive.write_bytes(b'exact-product-app')
        receipt = {'schema': 'nexgenvideo/workspace-ui-input/1', 'sourceSHA': identity['sourceSHA'],
                   'archiveSHA256': ci.sha(archive), 'appTreeSHA256': 'd' * 64}
        (runtime / 'workspace-ui-input.json').write_text(json.dumps(receipt))
        (runtime / 'bpy-source-receipt.json').write_text('{"source": "receipt"}')
        identity.update(archiveSHA256=ci.sha(archive), appTreeSHA256='d' * 64,
                        runtimeInputSHA256=ci.sha(runtime / 'workspace-ui-input.json'),
                        sourceReceiptSHA256=ci.sha(runtime / 'bpy-source-receipt.json'))
        return runtime, archive

    def test_retained_worker_checks_product_harness_validator_and_archive_independently(self):
        identity = self.retained_identity()
        runtime, archive = self.runtime_directory(identity)
        self.identity_file.write_text(json.dumps(identity))
        with patch.dict(os.environ, {'GITHUB_SHA': identity['harnessSourceSHA']}), \
             patch.object(ci, 'fingerprint', return_value=identity['validatorSHA256']):
            ci.verify_runtime(runtime, self.identity_file, ci.sha(self.identity_file))
            for changed in ({'harnessSourceSHA': 'f' * 40}, {'sourceSHA': identity['harnessSourceSHA']},
                            {'validatorSHA256': 'd' * 64}, {'retainedRelease': {}},
                            {'sourceComposition': {}}, {'schema': 'nexgenvideo/native-input/1'},
                            {'runtimeInputSHA256': 'f' * 64}, {'sourceReceiptSHA256': 'f' * 64},
                            {'appTreeSHA256': 'f' * 64}):
                self.identity_file.write_text(json.dumps({**identity, **changed}))
                with self.subTest(changed=changed), self.assertRaises(ValueError):
                    ci.verify_runtime(runtime, self.identity_file, ci.sha(self.identity_file))
            self.identity_file.write_text(json.dumps(identity)); archive.write_bytes(b'changed-app')
            with self.assertRaises(ValueError): ci.verify_runtime(runtime, self.identity_file, ci.sha(self.identity_file))

    def test_identity_of_an_app_built_in_this_run_allows_only_its_own_fields(self):
        built = {'schema': 'nexgenvideo/native-input/1', 'sourceSHA': 'a' * 40, 'runtimeReceiptsArtifactID': 9}
        self.assertEqual(ci.execution_source(built), 'a' * 40)
        for extra in ('packaging', 'harnessSourceSHA', 'retainedRelease', 'mountedInternalImage'):
            with self.subTest(extra=extra), self.assertRaisesRegex(ValueError, 'outside its schema'):
                ci.execution_source(built | {extra: {}})

    def lane_publication(self, destination, plan, lane, entries, attempt):
        """entries: id -> (evidence directory, recorded exit code); archives them exactly as a lane does."""
        destination.mkdir(parents=True)
        rows = []
        with patch.dict(os.environ, {'GITHUB_RUN_ATTEMPT': str(attempt)}):
            for item in next(value for value in plan['lanes'] if value['lane'] == lane)['entries']:
                if item['id'] not in entries:
                    continue
                evidence, code = entries[item['id']]
                ci.archive_evidence(evidence, self.identity_file, item['case'], float(item['scale']), destination / item['id'])
                rows.append({'id': item['id'], 'case': item['case'], 'scale': item['scale'], 'exitCode': code,
                             'elapsedSeconds': 1.0, 'leftoverProcesses': [],
                             'manifestSHA256': ci.sha(destination / item['id'] / 'evidence-manifest.json')})
        (destination / 'lane-result.json').write_text(json.dumps({'schema': 'nexgenvideo/native-lane/1', 'lane': lane,
            'runID': 77, 'attempt': attempt, 'identitySHA256': ci.sha(self.identity_file),
            'planSHA256': self.identity['planSHA256'], 'entries': rows}))
        return destination

    def lane_zip(self, publication):
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, 'w') as bundle:
            for path in sorted(publication.rglob('*')):
                if path.is_file(): bundle.writestr(str(path.relative_to(publication)), path.read_bytes())
        return stream.getvalue()

    def cards_plan(self):
        plan = self.root / 'plan.json'; plan.write_text(json.dumps(ci.native_plan('all', 'cards', '1')))
        self.identity['planSHA256'] = ci.sha(plan); self.identity_file.write_text(json.dumps(self.identity))
        return plan

    def test_retained_summary_requires_harness_job_and_evidence_origins(self):
        self.identity = self.retained_identity()
        plan = self.cards_plan()
        evidence = self.root / 'case'; self.cards(evidence)
        publication = self.lane_publication(self.root / 'publication', json.loads(plan.read_text()), 1,
                                            {'cards-100': (evidence, 0)}, 2)
        payload = self.lane_zip(publication); harness = self.identity['harnessSourceSHA']
        artifact = {'id': 3, 'name': 'native-lane-1-a2', 'expired': False,
            'workflow_run': {'id': 77, 'head_sha': harness}, 'digest': 'sha256:' + hashlib.sha256(payload).hexdigest()}
        job = {'id': 99, 'name': 'Native lane 1', 'run_id': 77, 'run_attempt': 2,
            'head_sha': harness, 'status': 'completed', 'conclusion': 'success'}
        def response(path):
            if '/artifacts?' in path: return {'artifacts': [artifact]}
            return {'jobs': [job] if '/attempts/2/' in path else []}
        with patch.dict(os.environ, {'GITHUB_SHA': harness}), patch.object(ci, 'fingerprint', return_value=self.identity['validatorSHA256']), \
             patch.object(ci, 'api', side_effect=response), \
             patch.object(ci, 'download_artifact', side_effect=lambda _, __, target: target.write_bytes(payload)):
            self.assertEqual(ci.summarize(self.root, self.root / 'valid', plan, self.identity_file, ci.sha(self.identity_file), remote=True), 0)
            for value in (job, artifact['workflow_run']):
                value['head_sha'] = self.identity['sourceSHA']
                with self.subTest(origin=value):
                    self.assertEqual(ci.summarize(self.root, self.root / ('wrong-' + str(len(value))), plan,
                        self.identity_file, ci.sha(self.identity_file), remote=True), 1)
                value['head_sha'] = harness

    def test_full_plan_is_the_exact_case_scale_product(self):
        plan = ci.selection('all')
        entries = plan['matrix']['include']
        self.assertEqual({(row['case'], row['scale']) for row in entries},
                         {(name, scale) for name in ALL_CASES for scale in (1, 1.25, 1.5)
                          if name != "embeddedtools" or scale == 1.5} - {(name, 1.25) for name in LONG_CASES})
        from workspace_ui_sections import SECTIONS
        # Each migrated case runs as its sections instead of one entry per scale.
        from workspace_ui_acceptance import case_scales
        self.assertEqual(len(entries), len(ALL_CASES) * 3 - 2 - 6
                         + sum(len(case_scales(case)) * (len(names) - 1) for case, names in SECTIONS.items()))
        self.assertEqual(len({row['id'] for row in entries}), len(entries))
        self.assertEqual(LONG_CASES, {'filmreview', 'hoststates', 'corefilmreview', 'performance', 'frames', 'performanceroles'})
        self.assertTrue(plan['batch']); self.assertTrue(plan['fullWorkspaceRequested'])
        narrow = ci.selection('all', 'frames', '1.5')
        self.assertEqual(narrow['matrix']['include'], [{'id': 'frames-150', 'case': 'frames', 'scale': 1.5}])
        self.assertFalse(narrow['batch']); self.assertFalse(narrow['fullWorkspaceRequested'])
        with patch('workspace_native_evidence.legacy_case', return_value=(True, [])):
            from workspace_native_evidence import validate_case
            for scale, accepted in ((1.0, True), (1.25, False)):
                self.assertEqual(validate_case('hoststates', [{'event': 'completed', 'case': 'hoststates', 'scale': scale}],
                                               Path('.'), scale)[0], accepted)
        for args in [('unknown', '', 'all'), ('filmreview', 'frames', '1'), ('all', '', '1.1')]:
            with self.subTest(args=args), self.assertRaises(ValueError): ci.selection(*args)

    def test_selection_errors_name_the_rejected_entry_and_its_scales(self):
        for args, message in [
                (('all', 'mediabrowser,hoststates', '1.25'), 'hoststates runs at 1, 1.5'),
                (('all', 'mediabrowser,embeddedtools', '1'), 'embeddedtools runs at 1.5'),
                (('all', 'mediabrowser,decisions-125'), "'mediabrowser'; expected only case-scale"),
                (('all', 'mediabrowser,unknown'), "'unknown'; expected only case names"),
                (('all', 'frames,frames'), 'Repeated native selection: frames')]:
            with self.subTest(args=args), self.assertRaises(ValueError) as raised:
                ci.selection(*args)
            self.assertIn(message, str(raised.exception))
        for scale, expected in (('1.5', ['mediabrowser-150', 'embeddedtools-150']),
                                ('all', ['mediabrowser-100', 'mediabrowser-125', 'mediabrowser-150', 'embeddedtools-150'])):
            self.assertEqual([row['id'] for row in ci.selection('all', 'mediabrowser,embeddedtools', scale)['matrix']['include']], expected)

    def test_selected_cases_share_the_runtime_without_claiming_full_coverage(self):
        subset = ci.selection('all', 'mediabrowser, frames,generationbatch')
        self.assertEqual(subset['cases'], ['mediabrowser', 'frames'])
        self.assertEqual([row['id'] for row in subset['matrix']['include']],
                         ['mediabrowser-100', 'mediabrowser-125', 'mediabrowser-150', 'frames-100', 'frames-150'])
        self.assertTrue(subset['batch'])
        self.assertFalse(subset['fullWorkspaceRequested'])
        for selected in ['mediabrowser,', 'frames, frames', 'mediabrowser,unknown']:
            with self.subTest(selected=selected), self.assertRaises(ValueError):
                ci.selection('all', selected)
        with self.assertRaises(ValueError):
            ci.selection('all', 'mediabrowser,embeddedtools', '1')

    def test_explicit_native_jobs_skip_unchanged_scales_without_claiming_full_coverage(self):
        labels = ['decisions-125', 'mediabrowser-100', 'mediabrowser-125', 'mediabrowser-150']
        plan = ci.selection('all', ','.join(labels))
        self.assertEqual([row['id'] for row in plan['matrix']['include']], labels)
        self.assertEqual(plan['cases'], ['decisions', 'mediabrowser'])
        self.assertFalse(plan['batch'])
        self.assertFalse(plan['fullWorkspaceRequested'])
        for args in [('all', 'decisions-125', '1.25'), ('all', 'decisions-125,decisions-125'),
                     ('mediabrowser', 'decisions-125'), ('all', 'mediabrowser,decisions-125'),
                     ('all', 'embeddedtools-100'), ('all', 'generationbatch-150'), ('all', 'mediabrowser-120'),
                     ('all', 'filmreview-125'), ('all', 'hoststates', '1.25'), ('hoststates', '', '1.25')]:
            with self.subTest(args=args), self.assertRaises(ValueError):
                ci.selection(*args)

    def test_lanes_place_every_selected_entry_once_longest_first_with_summed_ceilings(self):
        for args in [('all',), ('all', 'mediabrowser, frames,generationbatch'), ('all', 'decisions-125,mediabrowser-100'),
                     ('generationbatch',), ('filmreview', '', '1.5')]:
            with self.subTest(args=args):
                plan = ci.native_plan(*args)
                expected = [row['id'] for row in plan['matrix']['include']]
                if plan['batch']: expected.append('generationbatch')
                placed = [row['id'] for lane in plan['lanes'] for row in lane['entries']]
                self.assertEqual(sorted(placed), sorted(expected))
                self.assertEqual(len(placed), len(set(placed)))
                self.assertLessEqual(len(plan['lanes']), ci.LANES)
                self.assertTrue(all(lane['entries'] for lane in plan['lanes']))
                for lane in plan['lanes']:
                    ceiling = sum(ci.entry_ceiling(row['case'], row.get('section')) for row in lane['entries'])
                    self.assertGreaterEqual(lane['timeoutMinutes'] * 60, ceiling + ci.LANE_PREPARATION_MINUTES * 60)
                    self.assertTrue(all(ci.entry_ceiling(row['case'], row.get('section')) > ci.inner_limit(row['case'], row.get('section'))
                                        for row in lane['entries']))
                matrix = ci.lane_matrix(plan)['include']
                self.assertEqual([row['entries'].split(',') for row in matrix],
                                 [[row['id'] for row in lane['entries']] for lane in plan['lanes']])
                for row, lane in zip(matrix, plan['lanes']):
                    self.assertEqual(row['dialog'], any(item['case'] in ci.DIALOG_CASES for item in lane['entries']))
                    self.assertEqual(row['bible'], any(item['case'] in ci.BIBLE_CASES for item in lane['entries']))
                self.assertEqual(plan['lanes'], ci.assign_lanes(json.loads(json.dumps(plan))))
        batched = next(lane['entries'] for lane in ci.native_plan('all')['lanes']
                       if any(row['id'] == 'generationbatch' for row in lane['entries']))
        self.assertGreater(len(batched), 1); self.assertEqual(batched[-1]['id'], 'generationbatch')
        plan = ci.native_plan('all', 'hoststates,mediabrowser')
        first, second = plan['lanes']
        self.assertEqual([row['id'] for row in first['entries']][:1], ['hoststates-150'])
        self.assertEqual([row['id'] for row in second['entries']][:1], ['hoststates-100'])
        self.assertEqual(sum(row['case'] == 'hoststates' for row in first['entries'] + second['entries']), 2)
        self.assertEqual(ci.native_plan('all', 'mediabrowser', '1')['lanes'][0]['entries'],
                         [{'id': 'mediabrowser-100', 'case': 'mediabrowser', 'scale': 1.0}])
        self.assertEqual(ci.inner_limit('hoststates'), 1800 + ci.TEARDOWN_SECONDS)
        import re
        driver = (ci.ROOT / 'scripts/workspace_native_case.py').read_text()
        scenarios = re.search(r"scenario = case if case in \{([^}]*)\}", driver).group(1)
        # Export recovery starts one app and one dialog test per stage in its own module.
        self.assertEqual(set(re.findall(r"'(\w+)'", scenarios)) | {'exportrecovery'}, set(ci.DIALOG_CASES))
        self.assertEqual(ci.entry_ceiling('performance', 'film'),
                         ci.inner_limit('performance', 'film') + ci.ENTRY_GRACE_SECONDS + ci.ENTRY_OVERHEAD_SECONDS + ci.MODEL_LIMIT_SECONDS)
        self.assertGreaterEqual(ci.entry_ceiling('hoststates'), ci.inner_limit('hoststates') + ci.ENTRY_GRACE_SECONDS
                                + 2 * (ci.SWEEP_LIST_SECONDS + ci.SWEEP_TERM_SECONDS + ci.SWEEP_KILL_SECONDS + ci.STOP_SECONDS)
                                + ci.ARCHIVE_SECONDS)
        self.assertEqual(ci.entry_ceiling('generationbatch'), ci.inner_limit('generationbatch') + ci.ENTRY_GRACE_SECONDS
                         + ci.ENTRY_OVERHEAD_SECONDS + ci.PREFERENCE_SECONDS)

    def test_artifact_identity_rejects_other_source_repository_and_workflow(self):
        run = {'id': 77, 'repository': {'full_name': 'iret77/nexgenvideo'}, 'head_sha': 'a' * 40,
               'event': 'workflow_dispatch', 'path': '.github/workflows/ci-batch.yml'}
        artifact = {'id': 8, 'name': 'workspace-ui-app', 'expired': False, 'digest': 'sha256:' + 'b' * 64,
                    'workflow_run': {'id': 77, 'head_sha': 'a' * 40}}
        ci.require_artifact(run, artifact, 'a' * 40, 77, 'workspace-ui-app')
        for changed in ({'head_sha': 'd' * 40}, {'repository': {'full_name': 'someone/other'}},
                        {'path': '.github/workflows/unrelated.yml'}, {'event': 'pull_request'}):
            with self.subTest(changed=changed), self.assertRaises(ValueError):
                ci.require_artifact({**run, **changed}, artifact, 'a' * 40, 77, 'workspace-ui-app')
        for changed in ({'expired': True}, {'digest': ''}, {'workflow_run': {'id': 78, 'head_sha': 'a' * 40}}):
            with self.subTest(changed=changed), self.assertRaises(ValueError):
                ci.require_artifact(run, {**artifact, **changed}, 'a' * 40, 77, 'workspace-ui-app')

    def test_release_workspace_producer_does_not_bypass_identity_or_artifact_type(self):
        run = {'id': 77, 'repository': {'full_name': 'iret77/nexgenvideo'},
               'head_sha': 'a' * 40, 'event': 'workflow_dispatch',
               'path': '.github/workflows/release.yml'}
        artifact = {'id': 8, 'name': 'workspace-ui-app', 'expired': False,
                    'digest': 'sha256:' + 'b' * 64,
                    'workflow_run': {'id': 77, 'head_sha': 'a' * 40}}
        ci.require_artifact(run, artifact, 'a' * 40, 77, 'workspace-ui-app')
        for changed in ({'head_sha': 'd' * 40}, {'id': 78}, {'event': 'pull_request'},
                        {'repository': {'full_name': 'someone/other'}},
                        {'path': '.github/workflows/unrelated.yml'}):
            with self.subTest(run=changed), self.assertRaises(ValueError):
                ci.require_artifact({**run, **changed}, artifact, 'a' * 40, 77, 'workspace-ui-app')
        for changed in ({'expired': True}, {'digest': ''}, {'name': 'diagnostic-release-evidence'},
                        {'workflow_run': {'id': 78, 'head_sha': 'a' * 40}},
                        {'workflow_run': {'id': 77, 'head_sha': 'd' * 40}}):
            with self.subTest(artifact=changed), self.assertRaises(ValueError):
                ci.require_artifact(run, {**artifact, **changed}, 'a' * 40, 77, 'workspace-ui-app')
        for name in ('diagnostic-release-evidence', 'release-user-journey-input'):
            with self.subTest(name=name), self.assertRaises(ValueError):
                ci.require_artifact(run, {**artifact, 'name': name}, 'a' * 40, 77, name)

    def runtime_zip(self):
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, 'w') as bundle:
            for name in ('workspace-ui.tar.gz', 'bpy-source-receipt.json'):
                bundle.writestr(name, name.encode())
            receipt = {'schema': 'nexgenvideo/workspace-ui-input/1', 'sourceSHA': self.identity['sourceSHA'],
                       'archiveSHA256': hashlib.sha256(b'workspace-ui.tar.gz').hexdigest(),
                       'appTreeSHA256': 'd' * 64}
            bundle.writestr('workspace-ui-input.json', json.dumps(receipt))
        payload = stream.getvalue()
        self.identity.update(runtimeArtifactID=8, runtimeArtifactDigest='sha256:' + hashlib.sha256(payload).hexdigest())
        self.identity_file.write_text(json.dumps(self.identity))
        return payload

    def test_resolve_and_transfer_keep_the_original_producer_run(self):
        payload = self.runtime_zip()
        for producer_run, workflow in ((77, 'ci-batch'), (55, 'ci-batch'), (99, 'release')):
            with self.subTest(producer_run=producer_run):
                run = {'id': producer_run, 'repository': {'full_name': 'iret77/nexgenvideo'},
                       'head_sha': 'a' * 40, 'event': 'workflow_dispatch', 'path': f'.github/workflows/{workflow}.yml'}
                artifact = {'id': 8, 'name': 'workspace-ui-app', 'expired': False,
                            'digest': 'sha256:' + hashlib.sha256(payload).hexdigest(),
                            'workflow_run': {'id': producer_run, 'head_sha': 'a' * 40}}
                with patch.dict(os.environ, {'GITHUB_SHA': 'a' * 40}), \
                     patch.object(ci, 'api', side_effect=[run, artifact]) as api, \
                     patch.object(ci, 'outputs') as outputs:
                    ci.resolve(producer_run, 'workspace-ui-app', 8, self.identity_file)
                self.assertEqual([call.args[0] for call in api.call_args_list],
                                 [f'/actions/runs/{producer_run}', '/actions/artifacts/8'])
                outputs.assert_called_once_with({'artifact_id': '8', 'runtime_run_id': str(producer_run)})
                identity = json.loads(self.identity_file.read_text())
                self.assertEqual(identity['runtimeRunID'], producer_run)
                self.assertEqual(identity['runtimeArtifactID'], 8)
                self.assertEqual(identity['runtimeArtifactDigest'], artifact['digest'])
                self.assertEqual(identity['sourceSHA'], 'a' * 40)
                destination = self.root / f'producer-{producer_run}'
                with patch.object(ci, 'download_artifact') as download:
                    download.side_effect = lambda _, __, path: path.write_bytes(payload)
                    ci.download_runtime(self.identity_file, destination)
                download.assert_called_once_with(8, artifact['digest'],
                                                 self.root / 'native-runtime-transfer.zip')
                self.assertEqual({path.name for path in destination.iterdir()},
                                 {'workspace-ui.tar.gz', 'workspace-ui-input.json', 'bpy-source-receipt.json'})
                self.assertEqual((destination / 'workspace-ui.tar.gz').read_bytes(), b'workspace-ui.tar.gz')

    def receipts_zip(self):
        stream = io.BytesIO()
        receipt = {'schema': 'nexgenvideo/workspace-ui-input/1', 'sourceSHA': self.identity['sourceSHA'],
                   'archiveSHA256': hashlib.sha256(b'workspace-ui.tar.gz').hexdigest(), 'appTreeSHA256': 'd' * 64}
        with zipfile.ZipFile(stream, 'w') as bundle:
            bundle.writestr('workspace-ui-input.json', json.dumps(receipt))
            bundle.writestr('bpy-source-receipt.json', b'bpy-source-receipt.json')
        return stream.getvalue()

    def test_app_built_in_this_run_hands_over_receipts_without_the_large_bytes(self):
        payload, receipts = self.runtime_zip(), self.receipts_zip()
        run = {'id': 77, 'repository': {'full_name': 'iret77/nexgenvideo'}, 'head_sha': 'a' * 40,
               'event': 'workflow_dispatch', 'path': '.github/workflows/workspace-ui-acceptance.yml'}
        artifact = {'id': 8, 'name': 'workspace-ui-app', 'expired': False,
                    'digest': 'sha256:' + hashlib.sha256(payload).hexdigest(), 'workflow_run': {'id': 77, 'head_sha': 'a' * 40}}
        handed = {'id': 9, 'name': 'workspace-ui-receipts', 'expired': False,
                  'digest': 'sha256:' + hashlib.sha256(receipts).hexdigest(), 'workflow_run': {'id': 77, 'head_sha': 'a' * 40}}
        with patch.dict(os.environ, {'GITHUB_SHA': 'a' * 40}), patch.object(ci, 'outputs'), \
             patch.object(ci, 'api', side_effect=[run, artifact, handed]) as api:
            ci.resolve(77, 'workspace-ui-app', 8, self.identity_file, receipts_artifact_id=9)
        self.assertEqual(api.call_args_list[-1].args[0], '/actions/artifacts/9')
        identity = json.loads(self.identity_file.read_text())
        self.assertEqual((identity['runtimeArtifactID'], identity['runtimeReceiptsArtifactID']), (8, 9))
        self.assertEqual(identity['runtimeReceiptsArtifactDigest'], handed['digest'])
        destination = self.root / 'folded'
        with patch.object(ci, 'download_artifact', side_effect=lambda _, __, path: path.write_bytes(receipts)) as download:
            ci.download_runtime(self.identity_file, destination)
        download.assert_called_once_with(9, handed['digest'], self.root / 'native-runtime-transfer.zip')
        self.assertEqual({path.name for path in destination.iterdir()}, {'workspace-ui-input.json', 'bpy-source-receipt.json'})
        for changed in ({'name': 'workspace-ui-app'}, {'expired': True}, {'digest': 'sha256:'},
                        {'workflow_run': {'id': 78, 'head_sha': 'a' * 40}}, {'workflow_run': {'id': 77, 'head_sha': 'd' * 40}}):
            with self.subTest(changed=changed), patch.dict(os.environ, {'GITHUB_SHA': 'a' * 40}), patch.object(ci, 'outputs'), \
                 patch.object(ci, 'api', side_effect=[run, artifact, {**handed, **changed}]), self.assertRaises(ValueError):
                ci.resolve(77, 'workspace-ui-app', 8, self.identity_file, receipts_artifact_id=9)
        retained = {**run, 'id': 55, 'path': '.github/workflows/ci-batch.yml'}
        with patch.dict(os.environ, {'GITHUB_SHA': 'a' * 40}), patch.object(ci, 'outputs'), \
             patch.object(ci, 'api', side_effect=[retained, {**artifact, 'workflow_run': {'id': 55, 'head_sha': 'a' * 40}},
                                                  {**handed, 'workflow_run': {'id': 55, 'head_sha': 'a' * 40}}]), \
             self.assertRaisesRegex(ValueError, 'this run'):
            ci.resolve(55, 'workspace-ui-app', 8, self.identity_file, receipts_artifact_id=9)

    def test_folded_preparation_carries_the_run_build_validation_without_reacquiring(self):
        import consume_bpy_distributable_source as consume
        runtime = self.root / 'runtime'; runtime.mkdir()
        receipt = {'schema': 'nexgenvideo/workspace-ui-input/1', 'sourceSHA': 'a' * 40,
                   'archiveSHA256': 'e' * 64, 'appTreeSHA256': 'd' * 64}
        (runtime / 'workspace-ui-input.json').write_text(json.dumps(receipt))
        validation = {'archiveSHA256': '1' * 64, 'manifestSHA256': '2' * 64, 'closure': 'complete'}
        source = {'schema': 'nexgenvideo/bpy-source-receipt/1', 'validation': validation, 'origin': {'kind': 'actions'}}
        (runtime / 'bpy-source-receipt.json').write_text(json.dumps(source))
        (self.root / 'plan.json').write_text(json.dumps(ci.native_plan('all', 'cards', '1')))
        identity = {'schema': 'nexgenvideo/native-input/1', 'sourceSHA': 'a' * 40, 'runtimeArtifactID': 8,
                    'runtimeReceiptsArtifactID': 9, 'runtimeReceiptsArtifactDigest': 'sha256:' + 'f' * 64}
        self.identity_file.write_text(json.dumps(identity))
        with patch.object(consume, 'public_asset', return_value={'pinned': True}), \
             patch.object(consume, 'qualified_handoff', return_value=source) as handoff, \
             patch.object(consume, 'consume', side_effect=AssertionError('reacquired')), patch.object(ci, 'outputs'):
            ci.prepare(runtime, self.identity_file)
        self.assertEqual(handoff.call_args.args[1:], ({'pinned': True}, 'a' * 40))
        frozen = json.loads(self.identity_file.read_text())
        self.assertEqual(frozen['sourceClosure'], validation)
        self.assertEqual((frozen['sourceArchiveSHA256'], frozen['sourceManifestSHA256']), ('1' * 64, '2' * 64))
        self.assertEqual(frozen['archiveSHA256'], 'e' * 64)
        self.assertEqual(frozen['sourceReceiptSHA256'], ci.sha(runtime / 'bpy-source-receipt.json'))
        self.assertEqual(frozen['runtimeInputSHA256'], ci.sha(runtime / 'workspace-ui-input.json'))
        self.assertEqual(frozen['planSHA256'], ci.sha(self.root / 'plan.json'))
        self.assertEqual(frozen['sourceReuse']['state'], 'VALIDATED_BY_RUN_BUILD')
        self.assertTrue(frozen['sourceReuse']['semanticSourceValidationPerformed'])
        self.assertEqual(frozen['sourceReuseSHA256'], ci.sha(self.root / 'bpy-source-in-run.json'))
        (self.root / 'bpy-source-in-run.json').unlink()
        for changed in ({'schema': 'nexgenvideo/native-input/2'}, {'retainedRelease': {}}):
            self.identity_file.write_text(json.dumps({**identity, **changed}))
            with self.subTest(changed=changed), patch.object(consume, 'qualified_handoff', return_value=source), \
                 patch.object(ci, 'outputs'), self.assertRaises(ValueError):
                ci.prepare(runtime, self.identity_file)
        self.identity_file.write_text(json.dumps(identity))
        with patch.object(consume, 'qualified_handoff', side_effect=ValueError('not the qualified pair')), \
             patch.object(ci, 'outputs'), self.assertRaisesRegex(ValueError, 'qualified pair'):
            ci.prepare(runtime, self.identity_file)
        receipt['sourceSHA'] = 'e' * 40
        (runtime / 'workspace-ui-input.json').write_text(json.dumps(receipt))
        with patch.object(consume, 'public_asset', return_value={}), patch.object(consume, 'qualified_handoff', return_value=source), \
             patch.object(ci, 'outputs'), self.assertRaisesRegex(ValueError, 'does not bind'):
            ci.prepare(runtime, self.identity_file)

    def test_runtime_and_app_transfers_are_bound_to_the_frozen_identity_before_extracting(self):
        import retained_app_test_products as retained
        payload = self.runtime_zip()
        identity_sha = ci.sha(self.identity_file)
        artifact = {'id': self.identity['runtimeArtifactID'], 'digest': self.identity['runtimeArtifactDigest'], 'size_in_bytes': len(payload)}
        downloads = {'runtime': lambda target: ci.download_runtime(self.identity_file, target),
                     'app': lambda target: ci.download_app(target, self.identity_file, identity_sha)}
        for name, download in downloads.items():
            for sent, listed, reason in ((payload, artifact, None), (payload[:-1] + b'x', artifact, 'digest mismatch'),
                                         (payload, artifact | {'digest': 'sha256:' + 'f' * 64}, 'another digest')):
                with self.subTest(name, reason=reason), tempfile.TemporaryDirectory() as directory, \
                        patch.object(retained, 'api', return_value=listed), \
                        patch.object(retained, 'artifact_response', side_effect=lambda *_: Response(sent)):
                    target = Path(directory) / 'runtime'
                    if reason:
                        with self.assertRaisesRegex(ValueError, reason): download(target)
                        self.assertEqual(list(target.iterdir()), [])
                    else:
                        download(target)
                        self.assertEqual((target / 'workspace-ui.tar.gz').read_bytes(), b'workspace-ui.tar.gz')
        with patch.object(ci, 'download_artifact') as download, self.assertRaisesRegex(ValueError, 'identity changed'):
            ci.download_app(self.root / 'runtime', self.identity_file, 'f' * 64)
        download.assert_not_called()

    def test_runtime_receipt_rejects_changed_source_archive_and_invalid_tree(self):
        payload = self.runtime_zip()
        destination = self.root / 'runtime'; destination.mkdir()
        ci.extract_transfer(io.BytesIO(payload), destination,
                            {'workspace-ui.tar.gz', 'workspace-ui-input.json',
                             'bpy-source-receipt.json'})
        receipt = ci.runtime_receipt(destination, self.identity)
        path = destination / 'workspace-ui-input.json'
        for changed in ({'schema': 'unknown'}, {'sourceSHA': 'e' * 40},
                        {'archiveSHA256': 'f' * 64}, {'appTreeSHA256': ''},
                        {'appTreeSHA256': 7}, {'extra': 'not-declared'}):
            with self.subTest(changed=changed), self.assertRaises(ValueError):
                path.write_text(json.dumps({**receipt, **changed}))
                ci.runtime_receipt(destination, self.identity)
        path.write_text(json.dumps(receipt))
        (destination / 'workspace-ui.tar.gz').write_bytes(b'changed')
        with self.assertRaises(ValueError): ci.runtime_receipt(destination, self.identity)

    def test_runtime_transfer_rejects_missing_duplicate_extra_and_special_members(self):
        names = ['workspace-ui.tar.gz', 'workspace-ui-input.json',
                 'bpy-source-receipt.json']
        for variant in (names[:-1], names + ['extra'], names[:-1] + [names[0]], names):
            stream = io.BytesIO()
            with zipfile.ZipFile(stream, 'w') as bundle:
                for name in variant:
                    info = zipfile.ZipInfo(name)
                    if variant is names: info.external_attr = 0o120777 << 16
                    bundle.writestr(info, b'fixture')
            with self.subTest(variant=variant), tempfile.TemporaryDirectory() as target, self.assertRaises(ValueError):
                ci.extract_transfer(stream, Path(target), set(names))

    def test_native_worker_requires_exact_identity_and_app_bytes(self):
        runtime, archive = self.runtime_directory(self.identity)
        self.identity_file.write_text(json.dumps(self.identity))
        expected = ci.sha(self.identity_file)
        with patch.dict(os.environ, {'GITHUB_SHA': self.identity['sourceSHA']}), \
             patch.object(ci, 'fingerprint', return_value=self.identity['validatorSHA256']):
            ci.verify_runtime(runtime, self.identity_file, expected)
            archive.write_bytes(b'different-app')
            with self.assertRaisesRegex(ValueError, 'runtime changed'):
                ci.verify_runtime(runtime, self.identity_file, expected)
            self.identity_file.write_text(json.dumps({**self.identity, 'sourceSHA': 'e' * 40}))
            with self.assertRaisesRegex(ValueError, 'identity changed'):
                ci.verify_runtime(runtime, self.identity_file, expected)

    def test_native_worker_binds_every_transferred_file_to_the_frozen_identity(self):
        runtime, archive = self.runtime_directory(self.identity)
        self.identity_file.write_text(json.dumps(self.identity))
        expected = ci.sha(self.identity_file)
        with patch.dict(os.environ, {'GITHUB_SHA': self.identity['sourceSHA']}), \
             patch.object(ci, 'fingerprint', return_value=self.identity['validatorSHA256']):
            ci.verify_runtime(runtime, self.identity_file, expected)
            for name in ('workspace-ui-input.json', 'bpy-source-receipt.json'):
                original = (runtime / name).read_bytes()
                (runtime / name).write_bytes(original + b' ')
                with self.subTest(changed=name), self.assertRaisesRegex(ValueError, 'receipts changed'):
                    ci.verify_runtime(runtime, self.identity_file, expected)
                (runtime / name).write_bytes(original)
            (runtime / 'extra').write_bytes(b'unbound')
            with self.assertRaisesRegex(ValueError, 'unexpected files'):
                ci.verify_runtime(runtime, self.identity_file, expected)
            (runtime / 'extra').unlink()
            (runtime / 'bpy-source-receipt.json').unlink()
            (runtime / 'bpy-source-receipt.json').symlink_to(runtime / 'workspace-ui-input.json')
            with self.assertRaisesRegex(ValueError, 'unexpected files'):
                ci.verify_runtime(runtime, self.identity_file, expected)

    def test_full_evidence_tree_preserves_nested_media_and_hidden_proof(self):
        evidence = self.root / 'evidence'; evidence.mkdir()
        names = ['export-recovery-150/restarted-decoded/audio.f32', 'generation-recovery-150/history-output.wav',
                 'scale-150-frames-owner/Frame project.ngv/.exact-proof', 'generic-nle-150/Final cut.mp4']
        for name in names:
            path = evidence / name; path.parent.mkdir(parents=True, exist_ok=True); path.write_bytes(name.encode())
        publication = self.root / 'publication'
        ci.archive_evidence(evidence, self.identity_file, 'frames', 1.5, publication)
        restored = self.root / 'restored'; manifest = ci.unpack_evidence(publication, restored)
        self.assertEqual({row['path'] for row in manifest['files']}, {*names, 'case-result.json'})
        for name in names: self.assertEqual((restored / name).read_bytes(), name.encode())
        self.assertFalse(json.loads((restored / 'case-result.json').read_text())['completed'])

    def test_archive_stops_when_its_reserved_time_is_used_up(self):
        evidence = self.root / 'evidence'; evidence.mkdir()
        (evidence / 'film.mp4').write_bytes(b'0' * (3 * 1024 * 1024))
        clock = [0.0]

        def slow():
            clock[0] += ci.ARCHIVE_SECONDS / 3
            return clock[0]

        with patch('time.monotonic', side_effect=slow), self.assertRaisesRegex(TimeoutError, 'evidence archive exceeded'):
            ci.archive_evidence(evidence, self.identity_file, 'frames', 1.5, self.root / 'publication')
        self.assertFalse((self.root / 'publication/evidence-manifest.json').exists())

    def test_symlink_and_private_environment_refuse_publication(self):
        evidence = self.root / 'evidence'; evidence.mkdir()
        secret = self.root / 'outside'; secret.write_bytes(b'not-public')
        (evidence / 'escape').symlink_to(secret)
        with self.assertRaises(ValueError): ci.archive_evidence(evidence, self.identity_file, 'frames', 1, self.root / 'publication')
        with patch.dict(os.environ, {'NGV_EXAMPLE_FIXTURE_ROOT': 'private'}), self.assertRaises(ValueError):
            ci.archive_evidence(self.root / 'clean', self.identity_file, 'frames', 1, self.root / 'private-publication')

    def test_tampered_archive_and_escaping_members_fail_closed(self):
        evidence = self.root / 'evidence'; evidence.mkdir(); (evidence / 'proof').write_bytes(b'actual')
        publication = self.root / 'publication'
        ci.archive_evidence(evidence, self.identity_file, 'frames', 1, publication)
        with (publication / 'evidence.tar.gz').open('ab') as stream: stream.write(b'changed')
        with self.assertRaises(ValueError): ci.unpack_evidence(publication, self.root / 'bad')
        with tarfile.open(publication / 'evidence.tar.gz', 'w:gz') as archive:
            entry = tarfile.TarInfo('../escaped'); entry.size = 1; archive.addfile(entry, io.BytesIO(b'x'))
        manifest = json.loads((publication / 'evidence-manifest.json').read_text())
        manifest['archiveSHA256'] = ci.sha(publication / 'evidence.tar.gz')
        (publication / 'evidence-manifest.json').write_text(json.dumps(manifest))
        with self.assertRaises(ValueError): ci.unpack_evidence(publication, self.root / 'traversal')
        self.assertFalse((self.root / 'escaped').exists())

    def test_three_generation_processes_have_three_completions(self):
        complete = {'event': 'completed', 'case': 'generationrecovery', 'scale': 1.5}
        rows = [copy.deepcopy(complete) for _ in range(3)]
        with patch('workspace_ui_acceptance.generation_recovery_evidence', return_value=(True, [])):
            self.assertTrue(validate_case('generationrecovery', rows, self.root, 1.5)[0])
            self.assertFalse(validate_case('generationrecovery', rows[:2], self.root, 1.5)[0])
            self.assertFalse(validate_case('generationrecovery', rows + [complete], self.root, 1.5)[0])
        starts = [{'event': 'started', 'case': 'generationrecovery', 'scale': 1.5, 'restorationIgnored': True}] * 3
        self.assertTrue(validate_processes('generationrecovery', starts, 1.5))
        self.assertFalse(validate_processes('generationrecovery', starts[:2], 1.5))

    def cards(self, output, completed=True):
        output.mkdir()
        image = output / 'card.png'; image.write_bytes(b'\x89PNG\r\n\x1a\n' + b'fixture' * 200)
        rows = [{'event': 'started', 'case': 'cards', 'scale': 1, 'restorationIgnored': True},
                {'event': 'project-cards', 'width': 213, 'height': 170.4, 'openVerified': True,
                 'unavailableDisabled': True, 'unavailableContentSeparated': True, 'screenshot': 'card.png',
                 'opened': ['Claude Mouse.ngv'], 'unavailableFrames': [{'x': 0, 'y': 0, 'width': 1, 'height': 1}] * 3},
                {'event': 'completed', 'case': 'cards', 'scale': 1}]
        (output / 'scale-100.log').write_text('\n'.join(json.dumps(row) for row in rows))
        record = {'schema': 'nexgenvideo/native-case/1', 'identity': self.identity, 'case': 'cards', 'scale': 1,
                  'completed': completed, 'exitCode': 0, 'events': rows}
        (output / 'case-result.json').write_text(json.dumps(record))
        return record

    def test_result_cannot_replace_real_native_events_with_a_pass_flag(self):
        root = self.root / 'case'; record = self.cards(root)
        self.assertTrue(ci.verify_result(record, root, self.identity, 'cards', 1))
        for key, value in (('unavailableDisabled', False), ('opened', ['Claude Mouse.ngv', 'Unavailable Project.ngv']),
                           ('opened', []), ('unavailableFrames', [])):
            changed = copy.deepcopy(record); changed['events'][1][key] = value
            (root / 'scale-100.log').write_text('\n'.join(json.dumps(row) for row in changed['events']))
            with self.subTest(key=key, value=value):
                self.assertFalse(ci.verify_result(changed, root, self.identity, 'cards', 1))
        (root / 'scale-100.log').write_text('\n'.join(json.dumps(row) for row in record['events']))
        record['events'] = []
        self.assertFalse(ci.verify_result(record, root, self.identity, 'cards', 1))

    def test_summary_requires_all_expected_keys_and_does_not_use_an_older_success(self):
        plan_file = self.cards_plan(); plan = json.loads(plan_file.read_text())
        artifacts = self.root / 'artifacts'; artifacts.mkdir()
        for attempt, completed in ((1, True), (2, False)):
            evidence = self.root / ('attempt-' + str(attempt)); self.cards(evidence, completed=completed)
            self.lane_publication(artifacts / ('native-lane-1-a' + str(attempt)), plan, 1, {'cards-100': (evidence, 0)}, attempt)
        self.assertEqual(ci.summarize(artifacts, self.root / 'summary', plan_file, self.identity_file, ci.sha(self.identity_file)), 1)
        report = json.loads((self.root / 'summary/result.json').read_text())
        self.assertFalse(report['completed']); self.assertFalse(report['fullWorkspaceAcceptance'])
        self.assertEqual(report['results'][0]['originAttempt'], 2)
        empty = self.root / 'empty'; empty.mkdir()
        self.assertEqual(ci.summarize(empty, self.root / 'missing-summary', plan_file, self.identity_file, ci.sha(self.identity_file)), 1)

    def test_summary_requires_each_entry_exit_and_evidence_independently_within_a_lane(self):
        plan_file = self.root / 'plan.json'
        plan = ci.native_plan('all', 'cards'); plan_file.write_text(json.dumps(plan))
        self.identity['planSHA256'] = ci.sha(plan_file); self.identity_file.write_text(json.dumps(self.identity))
        def publish(name, codes, change=None):
            artifacts = self.root / name; artifacts.mkdir()
            for lane in plan['lanes']:
                entries = {}
                for row in lane['entries']:
                    evidence = self.root / (name + '-' + row['id']); self.cards(evidence)
                    log = [dict(item, scale=row['scale']) for item in json.loads((evidence / 'case-result.json').read_text())['events']]
                    (evidence / f"scale-{round(row['scale'] * 100)}.log").write_text('\n'.join(json.dumps(item) for item in log))
                    if row['scale'] != 1:
                        (evidence / 'scale-100.log').unlink()
                    record = json.loads((evidence / 'case-result.json').read_text()); record.update(scale=row['scale'], events=log)
                    (evidence / 'case-result.json').write_text(json.dumps(record))
                    entries[row['id']] = (evidence, codes.get(row['id'], 0))
                folder = self.lane_publication(artifacts / f"native-lane-{lane['lane']}-a2", plan, lane['lane'], entries, 2)
                if change: change(folder)
            return artifacts
        def results(artifacts):
            code = ci.summarize(artifacts, self.root / ('out-' + artifacts.name), plan_file, self.identity_file, ci.sha(self.identity_file))
            return code, {(row['case'], row['scale']): row['completed']
                          for row in json.loads((self.root / ('out-' + artifacts.name) / 'result.json').read_text())['results']}
        code, rows = results(publish('passing', {}))
        self.assertEqual(code, 0); self.assertTrue(all(rows.values())); self.assertEqual(len(rows), 3)
        code, rows = results(publish('one-failed', {'cards-125': 1}))
        self.assertEqual(code, 1)
        self.assertEqual(rows, {('cards', 1.0): True, ('cards', 1.25): False, ('cards', 1.5): True})
        def other_attempt(folder):
            record = json.loads((folder / 'lane-result.json').read_text()); record['attempt'] = 1
            (folder / 'lane-result.json').write_text(json.dumps(record))
        def repeated(folder):
            record = json.loads((folder / 'lane-result.json').read_text()); record['entries'].append(record['entries'][0])
            (folder / 'lane-result.json').write_text(json.dumps(record))
        def swapped(folder):
            record = json.loads((folder / 'lane-result.json').read_text()); record['entries'][0]['manifestSHA256'] = '0' * 64
            (folder / 'lane-result.json').write_text(json.dumps(record))
        for name, change in (('attempt', other_attempt), ('repeated', repeated), ('swapped', swapped)):
            with self.subTest(change=name):
                code, rows = results(publish(name, {}, change))
                self.assertEqual(code, 1); self.assertFalse(all(rows.values()))
        extra = publish('extra', {}); (extra / 'native-lane-9-a1').mkdir()
        self.assertEqual(results(extra)[0], 1)

    def test_summary_refuses_a_narrowed_plan_or_replaced_identity(self):
        plan = self.root / 'plan.json'; plan.write_text(json.dumps(ci.native_plan('all')))
        self.identity['planSHA256'] = ci.sha(plan)
        self.identity_file.write_text(json.dumps(self.identity))
        expected = ci.sha(self.identity_file)
        plan.write_text(json.dumps(ci.native_plan('all', 'cards', '1')))
        with self.assertRaisesRegex(ValueError, 'plan changed'):
            ci.summarize(self.root, self.root / 'summary', plan, self.identity_file, expected)
        self.identity_file.write_text(json.dumps({**self.identity, 'planSHA256': ci.sha(plan)}))
        with self.assertRaisesRegex(ValueError, 'identity changed'):
            ci.summarize(self.root, self.root / 'summary', plan, self.identity_file, expected)
        value = ci.native_plan('all', 'cards'); moved = value['lanes'][1]['entries'].pop()
        value['lanes'][0]['entries'].append(moved); plan.write_text(json.dumps(value))
        self.identity_file.write_text(json.dumps({**self.identity, 'planSHA256': ci.sha(plan)}))
        with self.assertRaisesRegex(ValueError, 'exactly once'):
            ci.summarize(self.root, self.root / 'summary', plan, self.identity_file, ci.sha(self.identity_file))

    def test_remote_summary_checks_latest_job_and_releases_each_extracted_tree(self):
        plan = self.cards_plan()
        evidence = self.root / 'case'; self.cards(evidence)
        publication = self.lane_publication(self.root / 'publication', json.loads(plan.read_text()), 1,
                                            {'cards-100': (evidence, 0)}, 2)
        payload = self.lane_zip(publication)
        artifact = {'id': 3, 'name': 'native-lane-1-a2', 'expired': False,
                    'workflow_run': {'id': 77, 'head_sha': self.identity['sourceSHA']},
                    'digest': 'sha256:' + hashlib.sha256(payload).hexdigest()}
        job = {'id': 99, 'name': 'workspace-ui-acceptance / Native lane 1', 'run_id': 77, 'run_attempt': 2,
               'head_sha': self.identity['sourceSHA'], 'status': 'completed', 'conclusion': 'failure'}

        def response(path):
            if '/artifacts?' in path: return {'artifacts': [artifact]}
            return {'jobs': [job] if '/attempts/2/' in path else []}

        def download(identifier, digest, destination):
            self.assertEqual(identifier, artifact['id']); self.assertEqual(digest, artifact['digest'])
            destination.write_bytes(payload)

        with patch.object(ci, 'api', side_effect=response), patch.object(ci, 'download_artifact', side_effect=download):
            target = self.root / 'remote-summary'
            self.assertEqual(ci.summarize(self.root, target, plan, self.identity_file, ci.sha(self.identity_file), remote=True), 0)
            self.assertEqual([path.name for path in target.iterdir()], ['result.json'])
            report = json.loads((target / 'result.json').read_text())
            self.assertEqual(report['results'][0]['originJobID'], 99)
            job['status'] = 'in_progress'
            self.assertEqual(ci.summarize(self.root, self.root / 'running-job', plan, self.identity_file,
                                          ci.sha(self.identity_file), remote=True), 1)
            job['status'] = 'completed'
            for name, extra in (('stray', b'unbound'), ('cards-100/extra', b'unbound')):
                stream = io.BytesIO()
                with zipfile.ZipFile(stream, 'w') as bundle, zipfile.ZipFile(io.BytesIO(payload)) as original:
                    for item in original.infolist(): bundle.writestr(item, original.read(item))
                    bundle.writestr(name, extra)
                changed = stream.getvalue()
                with self.subTest(extra=name), patch.object(ci, 'download_artifact', side_effect=lambda _, __, path: path.write_bytes(changed)):
                    self.assertEqual(ci.summarize(self.root, self.root / ('extra-' + name.replace('/', '-')), plan,
                                                  self.identity_file, ci.sha(self.identity_file), remote=True), 1)

    def test_newer_failed_job_without_an_artifact_overrides_prior_success(self):
        plan = self.cards_plan()
        artifact = {'name': 'native-lane-1-a1'}
        def response(path):
            if '/artifacts?' in path: return {'artifacts': [artifact]}
            attempt = 2 if '/attempts/2/' in path else 1
            return {'jobs': [{'name': 'Native lane 1', 'id': attempt, 'run_id': 77, 'run_attempt': attempt,
                             'head_sha': self.identity['sourceSHA'], 'status': 'completed',
                             'conclusion': 'failure' if attempt == 2 else 'success'}]}
        with patch.object(ci, 'api', side_effect=response), patch.object(ci, 'download_artifact') as download:
            self.assertEqual(ci.summarize(self.root, self.root / 'remote', plan, self.identity_file,
                                          ci.sha(self.identity_file), remote=True), 1)
            download.assert_not_called()

    def test_failed_only_resume_preserves_the_actual_older_success_attempt(self):
        plan = self.cards_plan()
        evidence = self.root / 'case'; self.cards(evidence)
        publication = self.lane_publication(self.root / 'publication', json.loads(plan.read_text()), 1,
                                            {'cards-100': (evidence, 0)}, 1)
        payload = self.lane_zip(publication)
        artifact = {'id': 3, 'name': 'native-lane-1-a1', 'expired': False,
                    'workflow_run': {'id': 77, 'head_sha': self.identity['sourceSHA']},
                    'digest': 'sha256:' + hashlib.sha256(payload).hexdigest()}
        job = {'id': 99, 'name': 'workspace-ui-acceptance / Native lane 1', 'run_id': 77, 'run_attempt': 1,
               'head_sha': self.identity['sourceSHA'], 'status': 'completed', 'conclusion': 'success'}
        for carried_over in (False, True):
            def response(path):
                if '/artifacts?' in path: return {'artifacts': [artifact]}
                return {'jobs': [job] if '/attempts/1/' in path or carried_over else []}

            def download(identifier, digest, destination):
                self.assertEqual((identifier, digest), (artifact['id'], artifact['digest']))
                destination.write_bytes(payload)

            with self.subTest(carried_over=carried_over), patch.object(ci, 'api', side_effect=response), \
                 patch.object(ci, 'download_artifact', side_effect=download):
                target = self.root / f'carried-{carried_over}'
                self.assertEqual(ci.summarize(self.root, target, plan, self.identity_file,
                                              ci.sha(self.identity_file), remote=True), 0)
                report = json.loads((target / 'result.json').read_text())
                self.assertEqual(report['results'][0]['originAttempt'], 1)
                self.assertEqual(report['results'][0]['originJobID'], 99)

    def test_a_failed_only_rerun_copy_keeps_the_origin_of_the_job_that_ran(self):
        ran = {'id': 99, 'name': 'Native lane 1', 'run_attempt': 1, 'runner_id': 3936, 'runner_name': 'runner-a',
               'started_at': '2026-12-16T01:25:44Z', 'completed_at': '2026-12-16T01:40:50Z',
               'conclusion': 'success', 'head_sha': 'f' * 40}
        # The copy GitHub lists under attempt 2: new ID and attempt, the execution of the job that ran.
        copy = {**ran, 'id': 100, 'run_attempt': 2}
        with patch.dict(os.environ, {'GITHUB_RUN_ATTEMPT': '2'}), \
                patch.object(ci, 'api', side_effect=lambda path: {'jobs': [copy if '/attempts/2/' in path else ran]}):
            self.assertEqual(ci.latest_lane_jobs({1})[1], (1, ran))
        for field, value in (('runner_id', 3937), ('runner_name', 'runner-b'), ('started_at', '2026-12-16T01:44:00Z'),
                             ('completed_at', '2026-12-16T01:59:00Z'), ('conclusion', 'failure')):
            rerun = {**copy, field: value}
            with self.subTest(field=field), patch.dict(os.environ, {'GITHUB_RUN_ATTEMPT': '2'}), \
                    patch.object(ci, 'api', side_effect=lambda path: {'jobs': [rerun if '/attempts/2/' in path else ran]}):
                self.assertEqual(ci.latest_lane_jobs({1})[1], (2, rerun))
        unstarted = {**ran, 'started_at': None, 'completed_at': None, 'conclusion': None}
        with patch.dict(os.environ, {'GITHUB_RUN_ATTEMPT': '2'}), patch.object(ci, 'api', side_effect=lambda path: {
                'jobs': [{**unstarted, 'id': 100, 'run_attempt': 2} if '/attempts/2/' in path else unstarted]}):
            self.assertEqual(ci.latest_lane_jobs({1})[1][0], 2)
        unassigned = {**ran, 'runner_id': None}
        with patch.dict(os.environ, {'GITHUB_RUN_ATTEMPT': '2'}), patch.object(ci, 'api', side_effect=lambda path: {
                'jobs': [{**unassigned, 'id': 100, 'run_attempt': 2} if '/attempts/2/' in path else unassigned]}):
            self.assertEqual(ci.latest_lane_jobs({1})[1][0], 2)

    def test_the_recorded_failed_only_rerun_keeps_lane_origins(self):
        recorded = json.loads((Path(__file__).parent / 'fixtures/native-failed-only-rerun-jobs.json').read_text())['attempts']

        def response(attempts):
            return lambda path: {'jobs': attempts[path.split('/attempts/')[1].split('/')[0]]}
        with patch.dict(os.environ, {'GITHUB_RUN_ATTEMPT': '2'}), patch.object(ci, 'api', side_effect=response(recorded)):
            jobs = ci.latest_lane_jobs({1, 2})
        first = {job['name']: job for job in recorded['1']}
        second = {job['name']: job for job in recorded['2']}
        # Lane 1 passed in attempt 1 and was only copied; lane 2 ran again in attempt 2.
        self.assertEqual(jobs[1], (1, first['Native lane 1']))
        self.assertEqual(jobs[2], (2, second['Native lane 2']))
        stale = copy.deepcopy(recorded)
        for job in stale['2']:
            if job['name'] == 'Native lane 1':
                job.update(started_at='2026-12-16T01:44:07Z', completed_at='2026-12-16T01:58:30Z')
        with patch.dict(os.environ, {'GITHUB_RUN_ATTEMPT': '2'}), patch.object(ci, 'api', side_effect=response(stale)):
            origin, job = ci.latest_lane_jobs({1, 2})[1]
        # A lane 1 job that ran again leaves the attempt-1 evidence stale, which the summary refuses.
        self.assertEqual((origin, job['id']), (2, second['Native lane 1']['id']))

    def test_later_listing_of_old_job_cannot_hide_newer_failure(self):
        old = {'id': 99, 'name': 'Native lane 1', 'run_attempt': 1, 'conclusion': 'success'}
        failed = {**old, 'id': 100, 'run_attempt': 2, 'conclusion': 'failure'}
        def response(path):
            return {'jobs': [failed if '/attempts/2/' in path else old]}
        with patch.dict(os.environ, {'GITHUB_RUN_ATTEMPT': '3'}), patch.object(ci, 'api', side_effect=response):
            self.assertEqual(ci.latest_lane_jobs({1})[1], (2, failed))

    def test_job_origin_is_strict_and_cannot_claim_a_future_attempt(self):
        for origin in (None, False, 0, -1, 1.0, '1', 2):
            job = {'id': 99, 'name': 'Native lane 1', 'run_attempt': origin}
            with self.subTest(origin=origin), patch.object(ci, 'api', return_value={'jobs': [job]}), \
                 self.assertRaisesRegex(ValueError, 'invalid origin'):
                ci.latest_lane_jobs({1})

    def test_one_origin_attempt_cannot_acquire_a_different_job_identity(self):
        def response(path):
            return {'jobs': [{'id': 99 if '/attempts/1/' in path else 100,
                             'name': 'Native lane 1', 'run_attempt': 1}]}
        with patch.object(ci, 'api', side_effect=response), self.assertRaisesRegex(ValueError, 'Conflicting'):
            ci.latest_lane_jobs({1})


class LegacyCaseObservationTests(unittest.TestCase):
    """Each recorded observation behind a legacy native flag must turn the case red when it regresses."""
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)

    def tearDown(self):
        self.temp.cleanup()

    def image(self, name):
        (self.root / name).write_bytes(b"\x89PNG\r\n\x1a\n" + b"fixture" * 200)
        return name

    def assert_defects(self, case, rows, defects):
        self.assertTrue(validate_case(case, rows, self.root, 1.5)[0])
        for label, change in defects.items():
            changed = copy.deepcopy(rows)
            change(changed)
            with self.subTest(defect=label):
                self.assertFalse(validate_case(case, changed, self.root, 1.5)[0])

    def completed(self, case):
        return {"event": "completed", "case": case, "scale": 1.5}

    def workspace_rows(self):
        from workspace_ui_acceptance import EXPECTED_INSPECTOR_CASES, EXPECTED_WORKSPACES
        rows = [{"event": "workspace", "workspace": name, "screenshot": self.image(name + ".png")} for name in sorted(EXPECTED_WORKSPACES)]
        rows += [{"event": "panels-hidden", "screenshot": self.image("hidden.png")},
                 {"event": "narrow-production", "screenshot": self.image("narrow.png"),
                  "workbenchControls": ["production.sidebar", "production.status"]},
                 {"event": "media-library", "assetCount": 500, "types": ["audio", "document", "image"],
                  "nestedFolderOpened": True, "workspaceStatePreserved": True, "searchSelectedAsset": "fixture-498",
                  "screenshot": self.image("library.png")},
                 {"event": "text-keyboard-isolation", **dict.fromkeys(("spaceEditsText", "deleteEditsText", "selectAllTargetsText",
                  "timelineUnchanged", "mediaUnchanged", "selectionUnchanged", "playbackUnchanged"), True)}]
        for family, keyframes in sorted(EXPECTED_INSPECTOR_CASES, key=str):
            row = {"event": "inspector", "family": family, "keyframes": keyframes}
            if keyframes == "open":
                row["laneLayoutEvidence"] = [{"screenshot": self.image(f"{family}-{mode}.png")} for mode in ("side", "stacked")]
            else:
                row["screenshot"] = self.image(f"{family}-{keyframes}.png")
            rows.append(row)
        rows.append({"event": "invariants", **dict.fromkeys(("liveStateUnchanged", "projectBytesUnchanged", "undoUnchanged",
            "workingCopyUnchanged"), True), "projectSHA256Before": "1" * 64, "projectSHA256After": "1" * 64,
            "workingCopySHA256Before": "2" * 64, "workingCopySHA256After": "2" * 64})
        return rows + [self.completed("workspace")]

    def test_workspace_invariants_require_unchanged_recorded_bytes(self):
        rows = self.workspace_rows()
        def invariant(key, value):
            return lambda changed: next(row for row in changed if row["event"] == "invariants").__setitem__(key, value)
        def library(key, value):
            return lambda changed: next(row for row in changed if row["event"] == "media-library").__setitem__(key, value)
        with patch("workspace_ui_acceptance.valid_keyframe_lane_evidence", return_value=True):
            self.assert_defects("workspace", rows, {
                "project bytes changed": invariant("projectSHA256After", "3" * 64),
                "working copy changed": invariant("workingCopySHA256After", "3" * 64),
                "project digest missing": invariant("projectSHA256Before", None),
                "undo changed": invariant("undoUnchanged", False),
                "nested folder not open": library("nestedFolderOpened", False),
                "another asset selected": library("searchSelectedAsset", "fixture-497"),
            })

    def analysis_rows(self):
        return [{"event": "analysis-interaction", "selectedStart": 6.0, "playedPosition": 6.4, "zoom": 2.0,
                 "initialWidth": 400.0, "zoomedWidth": 800.0, "fittedWidth": 400.0, "zoom4Width": 1600.0,
                 "laneSeeks": [
                     {"lane": "analysis.energy", "zoom": 4, "target": 1.5, "position": 1.502, "selectedStart": 0.0},
                     {"lane": "analysis.grid", "zoom": 4, "target": 4.5, "position": 4.497, "selectedStart": 0.0},
                     {"lane": "analysis.waveform", "zoom": 4, "target": 9, "position": 9.001, "selectedStart": 6.0},
                     {"lane": "analysis.grid", "zoom": 1, "target": 3, "position": 3.01, "selectedStart": 0.0},
                 ],
                 "scrubPlayedPosition": 9.3,
                 "fitRestored": True, "changedSourceDisabled": True, "savedProjectUnchanged": True,
                 "projectSHA256Before": "1" * 64, "projectSHA256After": "1" * 64,
                 "screenshots": [self.image(f"analysis-{index}.png") for index in range(3)]}, self.completed("analysis")]

    def test_analysis_requires_measured_zoom_fit_and_unchanged_project(self):
        def change(key, value):
            return lambda changed: changed[0].__setitem__(key, value)
        with patch("workspace_ui_acceptance.analysis_remeasurement_evidence", return_value=(True, [])):
            self.assert_defects("analysis", self.analysis_rows(), {
                "zoom did not double": change("zoomedWidth", 600.0),
                "fit did not restore": change("fittedWidth", 800.0),
                "width missing": change("initialWidth", None),
                "other start": change("selectedStart", 5.5),
                "project bytes changed": change("projectSHA256After", "2" * 64),
                "changed source still enabled": change("changedSourceDisabled", False),
                "zoom 4 did not widen the lanes": change("zoom4Width", 1200.0),
                "lane click missed its time": lambda changed: changed[0]["laneSeeks"][2].__setitem__("position", 6.0),
                "lane click kept the old section": lambda changed: changed[0]["laneSeeks"][2].__setitem__("selectedStart", 0.0),
                "zoomed lane click skipped": lambda changed: changed[0]["laneSeeks"].pop(1),
                "lane click at another zoom": lambda changed: changed[0]["laneSeeks"][0].__setitem__("zoom", 1),
                "playback restarted elsewhere": change("scrubPlayedPosition", 6.2),
                "playback never left the lane position": change("scrubPlayedPosition", 9.0),
            })

    def provenance_rows(self):
        origins = {"imported": {"Source": "Imported media", "Generation route": "Not applicable"},
                   "generated": {"Model ID": "native-image-fixture", "Provider": "fal.ai"},
                   "enhanced": {"Model ID": "native-image-fixture", "Provider": "Higgsfield"},
                   "offline": {"Source": "Imported media", "Generation route": "Not applicable"}}
        return [{"event": "asset-provenance", "families": ["imported", "generated", "enhanced", "offline"],
                 "expectedOrigins": origins, "renderedOrigins": copy.deepcopy(origins),
                 **dict.fromkeys(("syntheticReceipts", "exactOriginRendered", "originalSelected", "offlineActionsCorrect",
                                  "projectUnchanged", "legacyNameReadable"), True),
                 "projectSHA256Before": "1" * 64, "projectSHA256After": "1" * 64,
                 "workingCopySHA256Before": "2" * 64, "workingCopySHA256After": "2" * 64,
                 "viewportWidth": 440, "viewportHeight": 650,
                 "screenshots": [self.image(f"provenance-{index}.png") for index in range(7)]}, self.completed("provenance")]

    def test_provenance_requires_rendered_origins_and_unchanged_bytes(self):
        def change(key, value):
            return lambda changed: changed[0].__setitem__(key, value)
        def rendered(changed):
            changed[0]["renderedOrigins"]["generated"]["Provider"] = "Higgsfield"
        def missing_family(changed):
            del changed[0]["expectedOrigins"]["offline"]; del changed[0]["renderedOrigins"]["offline"]
        self.assert_defects("provenance", self.provenance_rows(), {
            "rendered origin differs": rendered,
            "family without origin": missing_family,
            "saved project changed": change("projectSHA256After", "3" * 64),
            "working copy changed": change("workingCopySHA256After", "3" * 64),
            "offline actions wrong": change("offlineActionsCorrect", False),
        })

    def musicvideo_rows(self):
        from workspace_ui_acceptance import MUSICVIDEO_V2_PHASES
        viewed = [{"phase": phase, "selectedPhase": phase, "currentPhase": "project_init", "decision": "Track",
                   "workflowControlsAbsent": True} for phase in MUSICVIDEO_V2_PHASES[2:]]
        checks = dict.fromkeys(("currentPhase", "noApprovals", "trackDecision", "timeline", "manifest", "costs",
                                "documentEdited", "undo", "workingBytes", "savedBytes"), True)
        return [{"event": "musicvideo-startup", "phases": MUSICVIDEO_V2_PHASES, "viewedPhases": viewed, "invariantChecks": checks,
                 **dict.fromkeys(("externalPackLoaded", "exactBinding", "libraryDidNotAssignTrack", "viewingDidNotAdvance",
                     "disabledApprovalDidNotMutate", "intakeCheckpointSettled", "artifactTabsExcludeWorkflowControls",
                     "pipelineRestored", "tasksReachable"), True),
                 "screenshots": [self.image(f"musicvideo-{index}.png") for index in range(3)]}, self.completed("musicvideo")]

    def test_musicvideo_requires_each_viewed_phase_observation(self):
        def viewed(index, key, value):
            return lambda changed: changed[0]["viewedPhases"][index].__setitem__(key, value)
        self.assert_defects("musicvideo", self.musicvideo_rows(), {
            "phase skipped": lambda changed: changed[0]["viewedPhases"].pop(3),
            "other phase selected": viewed(0, "selectedPhase", "project_init"),
            "viewing advanced": viewed(2, "currentPhase", "brief"),
            "Track decision lost": viewed(4, "decision", ""),
            "workflow controls shown": viewed(5, "workflowControlsAbsent", False),
            "saved bytes changed": lambda changed: changed[0]["invariantChecks"].__setitem__("savedBytes", False),
            "invariant omitted": lambda changed: changed[0]["invariantChecks"].pop("undo"),
        })


class BpyFollowupBindingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.identity = Path(self.temp.name) / 'original-app.json'
        self.run = {'id': 77, 'repository': {'full_name': 'iret77/nexgenvideo'},
                    'head_sha': 'a' * 40, 'event': 'workflow_dispatch',
                    'path': '.github/workflows/ci-batch.yml', 'status': 'completed', 'conclusion': 'failure'}
        steps = [{'name': n, 'status': 'completed', 'conclusion': 'success'} for n in
                 ('Build', 'Test', 'Bundle (debug, ad-hoc signed)', 'Upload .app artifact')]
        self.jobs = [{'id': 101, 'name': 'Core / Build & Test', 'status': 'completed',
                      'conclusion': 'success', 'steps': steps},
                     {'id': 102, 'name': 'Core / bpy-runtime / runtime', 'status': 'completed', 'conclusion': 'failure'}]
        self.artifacts = [{'id': 8, 'name': 'NexGenVideo-app', 'expired': False,
                           'digest': 'sha256:' + 'b' * 64, 'workflow_run': {'id': 77, 'head_sha': 'a' * 40}}]

    def tearDown(self):
        self.temp.cleanup()

    def api(self, path):
        if path == '/actions/runs/77':
            return self.run
        if '/jobs?' in path:
            return {'jobs': self.jobs}
        if '/artifacts?' in path:
            return {'artifacts': self.artifacts}
        raise AssertionError('Unexpected API route: ' + path)

    def resolve(self):
        with patch.dict(os.environ, {'GITHUB_SHA': 'd' * 40}), \
             patch.object(ci, 'api', side_effect=self.api), patch.object(ci, 'outputs') as emitted:
            result = ci.resolve_bpy_followup(77, self.identity)
        return result, emitted

    def test_original_app_source_is_separate_from_the_current_harness(self):
        result, emitted = self.resolve()
        self.assertEqual(result['scope'], 'original-app-diagnostic')
        self.assertEqual(result['appSourceSHA'], 'a' * 40)
        self.assertEqual(result['harnessSHA'], 'd' * 40)
        self.assertEqual(result['failedRuntimeJobID'], 102)
        self.assertEqual(json.loads(self.identity.read_text()), result)
        emitted.assert_called_once_with({'source_sha': 'a' * 40, 'artifact_id': '8', 'artifact_sha256': 'b' * 64})

    def test_foreign_or_incompatible_original_producers_are_rejected(self):
        original = copy.deepcopy(self.run)
        for change in ({'id': 78}, {'repository': {'full_name': 'foreign/repo'}}, {'head_sha': 'invalid'},
                       {'event': 'pull_request'}, {'path': '.github/workflows/release.yml'},
                       {'status': 'queued'}, {'conclusion': 'cancelled'}, {'conclusion': 'success'}):
            self.run = {**original, **change}
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.resolve()
        self.assertFalse(self.identity.exists())

    def test_only_a_failed_native_job_with_a_completed_original_build_can_resume(self):
        original = copy.deepcopy(self.jobs)
        changes = [('build-failed', lambda: self.jobs[0].update(conclusion='failure')),
                   ('skipped-test', lambda: self.jobs[0]['steps'][1].update(conclusion='skipped')),
                   ('missing-test', lambda: self.jobs[0]['steps'].pop(1)),
                   ('native-passed', lambda: self.jobs[1].update(conclusion='success')),
                   ('native-pending', lambda: self.jobs[1].update(status='in_progress')),
                   ('ambiguous-native', lambda: self.jobs.append(copy.deepcopy(self.jobs[1]))),
                   ('invalid-job', lambda: self.jobs[1].update(id=0))]
        for name, mutate in changes:
            self.jobs = copy.deepcopy(original)
            mutate()
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.resolve()
        self.assertFalse(self.identity.exists())

    def test_original_artifact_identity_cannot_be_swapped_or_ambiguous(self):
        original = copy.deepcopy(self.artifacts)
        for change in ({'expired': True}, {'digest': ''}, {'id': True},
                       {'workflow_run': {'id': 78, 'head_sha': 'a' * 40}},
                       {'workflow_run': {'id': 77, 'head_sha': 'f' * 40}}):
            self.artifacts = [{**original[0], **change}]
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.resolve()
        self.artifacts = [original[0], {**original[0], 'id': 9}]
        with self.assertRaises(ValueError):
            self.resolve()
        self.assertFalse(self.identity.exists())

    def test_binding_reads_later_inventory_pages_without_losing_the_original(self):
        def api(path):
            if path == '/actions/runs/77':
                return self.run
            kind = 'jobs' if '/jobs?' in path else 'artifacts'
            if 'page=1&' in path or path.endswith('page=1'):
                return {kind: [{'id': i, 'name': 'unrelated'} for i in range(100)]}
            return {kind: self.jobs if kind == 'jobs' else self.artifacts}

        with patch.dict(os.environ, {'GITHUB_SHA': 'd' * 40}), patch.object(ci, 'api', side_effect=api), \
             patch.object(ci, 'outputs'):
            result = ci.resolve_bpy_followup(77, self.identity)
        self.assertEqual(result['runtimeArtifactID'], 8)




class NativeLaneRunnerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.runner = self.root / 'runner'; self.runner.mkdir()
        self.plan_file = self.root / 'plan.json'
        # The model cases run only as sections; a whole long Bible case stands in for one here.
        self.models = patch.object(ci, 'MODEL_CASES', frozenset({'performanceroles'}))
        self.models.start()
        self.addCleanup(self.models.stop)
        self.plan = ci.native_plan('all', 'medialibrary,performanceroles,generationbatch')
        self.plan_file.write_text(json.dumps(self.plan))
        self.identity = {'sourceSHA': 'a' * 40, 'archiveSHA256': 'b' * 64, 'validatorSHA256': 'c' * 64,
                         'planSHA256': ci.sha(self.plan_file)}
        self.identity_file = self.root / 'identity.json'; self.identity_file.write_text(json.dumps(self.identity))
        self.executable = self.runner / 'native-runtime/NexGenVideo.app/Contents/MacOS/NexGenVideo'
        self.summary = self.root / 'summary.md'
        self.environment = patch.dict(os.environ, {'GITHUB_RUN_ID': '77', 'GITHUB_RUN_ATTEMPT': '2',
            'RUNNER_TEMP': str(self.runner), 'GITHUB_STEP_SUMMARY': str(self.summary)})
        self.environment.start()

    def tearDown(self):
        self.environment.stop(); self.temp.cleanup()

    def lane(self, number):
        return next(lane for lane in self.plan['lanes'] if lane['lane'] == number)

    def run_lane(self, number, launched, codes, listed=None, sha=None):
        lane = self.lane(number)
        test = self

        class Process:
            def __init__(self, command, env, **kwargs):
                test.assertTrue(kwargs['start_new_session']); test.assertIs(kwargs['stdin'], subprocess.DEVNULL)
                self.pid = 4000 + len(launched); self.command = command; self.calls = 0
                evidence = Path(command[3])
                test.assertEqual(list(evidence.iterdir()), [])
                (evidence / 'case-result.json').write_text(json.dumps({'command': command[1]}))
                launched.append({'command': command, 'env': env, 'evidence': evidence})

            def wait(self, timeout):
                self.calls += 1
                code = codes.get(Path(self.command[3]).parent.name, 0)
                if code == 'hang' and self.calls == 1:
                    raise subprocess.TimeoutExpired(self.command, timeout)
                return -15 if code == 'hang' else code

        with patch.object(ci.subprocess, 'Popen', Process), patch.object(ci.subprocess, 'run') as run, \
             patch.object(ci, 'stop_leftovers', return_value=[]) as leftovers, \
             patch.object(ci, 'end_dictation', side_effect=lambda: [900 + len(launched)]), \
             patch.object(ci, 'provide_models') as models, patch.object(ci.os, 'killpg') as killpg:
            code = ci.run_lane(self.plan_file, self.identity_file, sha or ci.sha(self.identity_file), number,
                               listed if listed is not None else ','.join(row['id'] for row in lane['entries']),
                               self.executable, self.runner / 'native-lane', self.runner / 'native-lane-publication',
                               str(self.root / 'bible/bin/python'))
        return code, run, leftovers, models, killpg

    def test_lane_runs_every_entry_isolated_and_archives_each_after_failures(self):
        self.assertEqual([row['id'] for row in self.lane(1)['entries']], ['performanceroles-150', 'medialibrary-100', 'medialibrary-125'])
        self.assertEqual([row['id'] for row in self.lane(2)['entries']], ['performanceroles-100', 'medialibrary-150', 'generationbatch'])
        launched = []
        code, run, leftovers, models, killpg = self.run_lane(2, launched, {'performanceroles-100': 1, 'medialibrary-150': 'hang'})
        self.assertEqual(code, 1)
        publication = self.runner / 'native-lane-publication'
        record = json.loads((publication / 'lane-result.json').read_text())
        self.assertEqual((record['lane'], record['runID'], record['attempt']), (2, 77, 2))
        self.assertEqual([row['id'] for row in record['entries']], [row['id'] for row in self.lane(2)['entries']])
        self.assertEqual({row['id']: row['exitCode'] for row in record['entries']},
                         {'performanceroles-100': 1, 'generationbatch': 0, 'medialibrary-150': 124})
        import signal
        killpg.assert_called_once_with(4001, signal.SIGTERM)
        homes = [item['env']['HOME'] for item in launched]
        temporaries = [item['env']['TMPDIR'] for item in launched]
        self.assertEqual(len(set(homes)), 3); self.assertEqual(len(set(temporaries)), 3)
        self.assertEqual(len({item['evidence'] for item in launched}), 3)
        for item, row in zip(launched, record['entries']):
            self.assertEqual(item['env']['CFFIXED_USER_HOME'], item['env']['HOME'])
            self.assertTrue(Path(item['env']['HOME']).is_relative_to(self.runner))
            self.assertTrue(item['env']['TMPDIR'].startswith('/tmp/ngv-'))
            self.assertFalse(Path(item['env']['HOME']).exists()); self.assertFalse(Path(item['env']['TMPDIR']).exists())
            manifest = publication / row['id'] / 'evidence-manifest.json'
            self.assertEqual(row['manifestSHA256'], ci.sha(manifest))
            restored = ci.unpack_evidence(publication / row['id'], self.root / ('restored-' + row['id']))
            self.assertEqual((restored['case'], restored['scale'], restored['attempt']), (row['case'], row['scale'], 2))
        commands = {row['id']: item['command'] for item, row in zip(launched, record['entries'])}
        self.assertEqual(commands['generationbatch'][1:], [str(ci.ROOT / 'scripts/workspace_native_case.py'),
                         str(self.executable), str(launched[2]['evidence'])])
        self.assertEqual(commands['performanceroles-100'][0], str(self.root / 'bible/bin/python'))
        self.assertEqual(commands['performanceroles-100'][4:], ['--case', 'performanceroles', '--scale', '1.0'])
        self.assertEqual(commands['medialibrary-150'][0], sys.executable)
        run.assert_called_once()
        self.assertEqual(run.call_args.args[0], ['defaults', 'write', '-g', 'AppleKeyboardUIMode', '-int', '2'])
        self.assertEqual(run.call_args.kwargs['env']['HOME'], homes[2])
        models.assert_called_once()
        self.assertEqual(str(models.call_args.args[1]), homes[0])
        self.assertEqual([call.args[1] for call in leftovers.call_args_list], ['before', 'after'] * 3)
        # Dictation is ended before each entry starts its app.
        self.assertEqual([row['endedDictation'] for row in record['entries']], [[900], [901], [902]])
        self.assertTrue(all(str(self.executable.parents[2]) in call.args[0] for call in leftovers.call_args_list))
        summary = self.summary.read_text()
        for row in record['entries']:
            self.assertIn('| ' + row['id'] + ' |', summary)

    def test_an_entry_without_its_directories_fails_alone(self):
        launched, create = [], Path.mkdir

        def mkdir(path, *args, **kwargs):
            if path.parent.name == 'performanceroles-100' and path.name == 'home':
                raise OSError('No space left on device')
            return create(path, *args, **kwargs)
        with patch.object(Path, 'mkdir', mkdir):
            code = self.run_lane(2, launched, {})[0]
        record = json.loads((self.runner / 'native-lane-publication/lane-result.json').read_text())
        self.assertEqual(code, 1); self.assertEqual(len(launched), 2)
        self.assertEqual([row['exitCode'] for row in record['entries']], [1, 0, 0])
        self.assertIn('No space left', record['entries'][0]['error'])

    def test_lane_refuses_entries_or_plan_other_than_the_frozen_identity(self):
        for listed in ('medialibrary-150', 'medialibrary-125,performanceroles-150,medialibrary-150', ''):
            with self.subTest(listed=listed), self.assertRaisesRegex(ValueError, 'frozen plan'):
                self.run_lane(2, [], {}, listed=listed)
        with self.assertRaisesRegex(ValueError, 'identity changed'):
            self.run_lane(2, [], {}, sha='0' * 64)
        self.plan_file.write_text(json.dumps({**self.plan, 'lanes': self.plan['lanes'][:1]}))
        self.identity_file.write_text(json.dumps({**self.identity, 'planSHA256': ci.sha(self.plan_file)}))
        with self.assertRaisesRegex(ValueError, 'lane plan changed'):
            self.run_lane(1, [], {})
        self.assertFalse((self.runner / 'native-lane').exists())

    def test_dictation_of_an_earlier_entry_ends_and_a_restarted_one_is_left(self):
        import signal
        dictation = '/System/Library/Input Methods/DictationIM.app/Contents/MacOS/DictationIM'
        running = {41: dictation, 42: '/Applications/Other.app/Contents/MacOS/Other'}
        killed = []

        def listing(*_, **__):
            return subprocess.CompletedProcess([], 0, ''.join(f'{pid} 1 {command}\n' for pid, command in running.items()), '')

        def kill(pid, sent):
            killed.append((pid, sent))
            if sent == signal.SIGKILL:
                del running[pid]; running[43] = dictation
        clock = iter(range(1000))
        with patch.object(ci.subprocess, 'run', side_effect=listing), patch.object(ci.os, 'kill', side_effect=kill), \
             patch('time.sleep'), patch('time.monotonic', side_effect=lambda: next(clock)):
            self.assertEqual(ci.end_dictation(), [41])
        self.assertEqual(killed, [(41, signal.SIGTERM), (41, signal.SIGKILL)])

    def test_leftover_detection_spares_the_runner_and_kills_only_lane_processes(self):
        root = str(self.executable.parents[2])
        listing = (f'{os.getpid()} {os.getppid()} python3 run-lane --executable {self.executable}\n'
                   f'{os.getppid()} 1 /bin/bash {root}/step.sh\n'
                   f'501 1 {self.executable} -ApplePersistenceIgnoreState YES\n'
                   f'502 501 {root}/Contents/Helpers/NexGenVideoBpyService\n'
                   '503 1 /usr/bin/xcodebuild test-without-building -xctestrun /elsewhere/other.xctestrun\n'
                   'malformed line\n')
        with patch.object(ci.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, listing, '')):
            self.assertEqual([pid for pid, _ in ci.lane_processes([root])], [501, 502])
        with patch.object(ci, 'lane_processes', side_effect=[[(7, 'app')], [(7, 'app')], [(7, 'app')], []]), \
             patch('time.monotonic', side_effect=[0, 5, 6, 11, 11, 11, 12, 12]), patch('time.sleep'), patch.object(ci.os, 'kill') as kill:
            records = ci.stop_leftovers([root], 'after')
        import signal
        self.assertEqual([call.args for call in kill.call_args_list], [(7, signal.SIGTERM), (7, signal.SIGKILL)])
        self.assertEqual(records, [{'pid': 7, 'command': 'app', 'phase': 'after', 'signal': 'KILL'}])
        with patch.object(ci, 'lane_processes', return_value=[(8, 'app')]), \
             patch('time.monotonic', side_effect=[0, 11, 11, 11, 12, 12, 17]), patch('time.sleep'), patch.object(ci.os, 'kill'), self.assertRaisesRegex(RuntimeError, 'survived'):
            ci.stop_leftovers([root], 'before')

    def test_slow_process_queries_stay_inside_the_time_reserved_for_a_sweep(self):
        root, clock, answered = str(self.executable.parents[2]), [0.0], [False]

        def query(command, timeout, **_):
            # The first listing needs almost its whole limit; every later one hangs until its own limit.
            if not answered[0]:
                answered[0] = True; clock[0] += timeout
                return subprocess.CompletedProcess(command, 0, f'501 1 {self.executable}\n', '')
            clock[0] += timeout
            raise subprocess.TimeoutExpired(command, timeout)

        with patch.object(ci.subprocess, 'run', side_effect=query), patch('time.monotonic', side_effect=lambda: clock[0]), \
             patch('time.sleep', side_effect=lambda seconds: clock.__setitem__(0, clock[0] + seconds)), \
             patch.object(ci.os, 'kill') as kill, self.assertRaises(subprocess.TimeoutExpired):
            ci.stop_leftovers([root], 'after')
        import signal
        self.assertEqual([call.args for call in kill.call_args_list], [(501, signal.SIGTERM), (501, signal.SIGKILL)])
        self.assertLessEqual(clock[0], ci.SWEEP_SECONDS)

    def test_fallback_copy_of_the_models_has_the_remaining_time_only(self):
        cache, home = self.root / 'cache', self.root / 'home'
        (cache / 'Library').mkdir(parents=True); home.mkdir()
        clock, limits = [0.0], []

        def command(arguments, timeout, **_):
            limits.append(timeout); clock[0] += 400
            if len(limits) == 1:
                raise subprocess.CalledProcessError(1, arguments)
            return subprocess.CompletedProcess(arguments, 0)

        with patch.object(ci.subprocess, 'run', side_effect=command), patch('time.monotonic', side_effect=lambda: clock[0]):
            ci.provide_models(cache, home, 1200)
        self.assertEqual(limits, [1200, 800, 400])


class BuildSourceAcquisitionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.environment = patch.dict(os.environ, {'GITHUB_SHA': 'a' * 40}); self.environment.start()

    def tearDown(self):
        self.environment.stop(); self.temp.cleanup()

    def test_background_acquisition_requires_full_consumption_then_pair_validation(self):
        directory = self.root / 'source'
        for consumed, verified, expected in ((0, None, 0), (3, None, 3), (0, subprocess.CalledProcessError(1, 'verify'), 1)):
            status = self.root / f'status-{consumed}-{bool(verified)}.json'
            results = [subprocess.CompletedProcess([], consumed)] + ([verified] if verified else [subprocess.CompletedProcess([], 0)])
            with self.subTest(consumed=consumed, verified=verified), patch.object(ci.subprocess, 'run', side_effect=results) as run:
                ci.acquire_source(directory, status)
            record = json.loads(status.read_text())
            self.assertEqual(record['exitCode'], expected)
            calls = [call.args[0] for call in run.call_args_list]
            self.assertEqual(calls[0][1:], [str(ci.ROOT / 'scripts/consume_bpy_distributable_source.py'), '--output-directory',
                                            str(directory), '--source-sha', 'a' * 40])
            self.assertNotIn('--receipt', calls[0])
            self.assertEqual(len(calls), 1 if consumed else 2)
            if not consumed:
                self.assertEqual(calls[1][1], str(ci.ROOT / 'scripts/verify_bpy_distributable_source.py'))
            self.assertEqual(run.call_args_list[0].kwargs['timeout'], ci.SOURCE_LIMIT_SECONDS)
        with patch.object(ci.subprocess, 'run', side_effect=subprocess.TimeoutExpired('consume', 1)):
            ci.acquire_source(directory, self.root / 'timeout.json')
        self.assertEqual(json.loads((self.root / 'timeout.json').read_text())['exitCode'], 1)

    def test_compile_waits_only_for_a_finished_successful_acquisition(self):
        log = self.root / 'source.log'; log.write_text('acquired')
        process = self.root / 'source.pid'; process.write_text(str(os.getpid()))
        status = self.root / 'status.json'
        for code, expected in ((0, 0), (1, 1), (None, 1)):
            status.write_text(json.dumps({'exitCode': code}))
            with self.subTest(code=code):
                self.assertEqual(ci.wait_source(status, log, process), expected)
        status.unlink()
        finished = subprocess.run([sys.executable, '-c', 'import os; print(os.getpid())'], capture_output=True, text=True, check=True)
        process.write_text(finished.stdout.strip())
        with self.assertRaisesRegex(ValueError, 'did not finish'):
            ci.wait_source(status, log, process, limit=30)


class NativeIdleWatchdogTests(unittest.TestCase):
    def run_native(self, script, idle):
        import sys
        from file_dialog_ui import wait_for_native
        from workspace_native_case import evidence_progress
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            with subprocess.Popen([sys.executable, "-I", "-c", script, directory], stdin=subprocess.DEVNULL) as native:
                try:
                    return wait_for_native(native, None, 60, idle=idle, progress=lambda: evidence_progress(output))
                finally:
                    if native.poll() is None:
                        native.kill(); native.wait()

    def test_silent_native_run_ends_at_its_idle_limit_not_its_ceiling(self):
        with self.assertRaises(subprocess.TimeoutExpired) as raised:
            self.run_native("import time; time.sleep(60)", idle=2)
        self.assertEqual(raised.exception.timeout, 2)

    def test_native_run_that_keeps_writing_evidence_outlives_its_idle_limit(self):
        script = ("import pathlib, sys, time\n"
                  "for index in range(6):\n"
                  "    (pathlib.Path(sys.argv[1]) / 'progress.json').write_text(str(index)); time.sleep(0.8)\n")
        self.assertEqual(self.run_native(script, idle=2), 0)

    def test_a_killed_case_completes_its_progress_document_from_the_journal(self):
        from workspace_native_case import rebuild_progress
        lines = [{'stage': 'old', 'uptime': 5, 'from': 0, 'interactions': ['a'], 'screenshots': ['1.png'], 'screenshotUptimes': [[5]]},
                 {'stage': 'open', 'uptime': 7, 'from': 1, 'interactions': ['b'], 'screenshots': ['2.png'], 'screenshotUptimes': [[7]]},
                 {'stage': 'save', 'uptime': 8, 'from': 1, 'interactions': ['b2', 'c'], 'diagnostic': 'key=1'}]
        base = {'stage': 'old', 'persistedUptime': 5, 'interactions': ['a'], 'screenshots': ['1.png'],
                'screenshotUptimes': [[5]], 'latestField': {}, 'diagnostic': 'key=0', 'failure': None}
        for stored in (None, base):
            with self.subTest(stored=bool(stored)), tempfile.TemporaryDirectory() as directory:
                output = Path(directory) / 'scale-100'; output.mkdir()
                if stored:
                    (output / 'visual.json').write_text(json.dumps(stored))
                (output / 'visual.journal.jsonl').write_text(''.join(json.dumps(line) + '\n' for line in lines) + '{"stage": "cu')
                rebuild_progress(Path(directory))
                value = json.loads((output / 'visual.json').read_text())
                self.assertEqual((value['stage'], value['interactions'], value['screenshots'], value['diagnostic']),
                                 ('save', ['a', 'b2', 'c'], ['1.png', '2.png'], 'key=1'))

    def test_incomplete_case_names_its_newest_evidence_writes(self):
        from workspace_native_case import latest_writes
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            (output / 'nested').mkdir()
            for name, moment in (('nested/old.json', 1), ('nested', 2), ('new.json', 3), ('case-result.json', 4)):
                path = output / name
                if not path.exists():
                    path.write_text('{}')
                os.utime(path, ns=(moment * 10**9, moment * 10**9))
            self.assertEqual([row['path'] for row in latest_writes(output)], ['new.json', 'nested/', 'nested/old.json'])


if __name__ == '__main__': unittest.main()
