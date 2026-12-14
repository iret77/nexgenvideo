"""Negative qualification fixtures; these files do not claim a native owner run."""
import copy
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
import urllib.error
import zipfile
from unittest.mock import patch

import workspace_native_ci as ci
from workspace_native_case import validate_processes
from workspace_native_evidence import validate_case
from workspace_ui_acceptance import ALL_CASES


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
                  "stored-earlier-session", "stored-treatment-v1-findings", "stored-treatment-v1-coda",
                  "stored-treatment-v2-findings", "stored-treatment-v2-coda")]
        for image in images:
            (directory / image).write_bytes(b"\x89PNG\r\n\x1a\n" + b"fixture" * 200)
        draft = "Keep the camera direction."
        reply = [
            {"kind": "pointer", "id": "agent.transcript.reply"},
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
            "treatment.finding.endingTurn.closing", "treatment.finding.endingTurn.closing")]}
        (directory / "production-activity-history.json").write_text(json.dumps(progress))
        return {"event": "production-activity-history", "viewport": "960pt", "scale": 1.5}

    def test_storyboard_requires_the_visible_blocked_reply_to_the_recorded_result(self):
        rows = self.storyboard_fixture()
        path = self.root / "production-activity-history-150/production-activity-history.json"
        original = json.loads(path.read_text())
        for defect in ("target", "editor", "draft", "missing-send", "enabled", "reason", "clipped", "screenshot"):
            altered = copy.deepcopy(original)
            actions = altered["interactions"]
            state = actions[3]["evidence"]
            if defect == "target": state["target"] = "00000000-0000-0000-0000-000000000001"
            elif defect == "editor": actions[2]["field"]["editorText"] = ""
            elif defect == "draft": state["draft"] = ""
            elif defect == "missing-send": del state["sendEnabled"]
            elif defect == "enabled": state["sendEnabled"] = True
            elif defect == "reason": state["reason"] = ""
            elif defect == "clipped": actions[4]["ids"].pop()
            elif defect == "screenshot": altered["screenshots"].pop(0)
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
        plan = self.root / "production-activity-history-150/structure-sample/treatment/causality/v2.json"
        changed = json.loads(plan.read_bytes())
        for check in changed["draft"]["changeReview"]["checks"]:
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
                       "legacy-contract", "legacy-enrollment", "gates-bytes-changed", "project-bytes-changed",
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
            elif defect == "legacy-enrollment": changed[1]["productionScreens"][1]["enrollmentOffered"] = True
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

    def test_retained_worker_checks_product_harness_validator_and_archive_independently(self):
        runtime = self.root / 'runtime'; runtime.mkdir()
        archive = runtime / 'workspace-ui.tar.gz'; archive.write_bytes(b'exact-product-app')
        identity = self.retained_identity(); identity['archiveSHA256'] = ci.sha(archive)
        self.identity_file.write_text(json.dumps(identity))
        with patch.dict(os.environ, {'GITHUB_SHA': identity['harnessSourceSHA']}), \
             patch.object(ci, 'fingerprint', return_value=identity['validatorSHA256']):
            ci.verify_runtime(runtime, self.identity_file, ci.sha(self.identity_file))
            for changed in ({'harnessSourceSHA': 'f' * 40}, {'sourceSHA': identity['harnessSourceSHA']},
                            {'validatorSHA256': 'd' * 64}, {'retainedRelease': {}},
                            {'sourceComposition': {}}, {'schema': 'nexgenvideo/native-input/1'}):
                self.identity_file.write_text(json.dumps({**identity, **changed}))
                with self.subTest(changed=changed), self.assertRaises(ValueError):
                    ci.verify_runtime(runtime, self.identity_file, ci.sha(self.identity_file))
            self.identity_file.write_text(json.dumps(identity)); archive.write_bytes(b'changed-app')
            with self.assertRaises(ValueError): ci.verify_runtime(runtime, self.identity_file, ci.sha(self.identity_file))

    def test_retained_summary_requires_harness_job_and_evidence_origins(self):
        self.identity = self.retained_identity()
        plan = self.root / 'plan.json'; plan.write_text(json.dumps(ci.selection('all', 'cards', '1')))
        self.identity['planSHA256'] = ci.sha(plan); self.identity_file.write_text(json.dumps(self.identity))
        evidence = self.root / 'case'; self.cards(evidence)
        publication = self.root / 'publication'; ci.archive_evidence(evidence, self.identity_file, 'cards', 1, publication)
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, 'w') as bundle:
            for path in publication.iterdir(): bundle.writestr(path.name, path.read_bytes())
        payload = stream.getvalue(); harness = self.identity['harnessSourceSHA']
        artifact = {'id': 3, 'name': 'native-evidence-cards-100-a2', 'expired': False,
            'workflow_run': {'id': 77, 'head_sha': harness}, 'digest': 'sha256:' + hashlib.sha256(payload).hexdigest()}
        job = {'id': 99, 'name': 'Native cards-100', 'run_id': 77, 'run_attempt': 2,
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
                          if name != "embeddedtools" or scale == 1.5})
        self.assertEqual(len(entries), len(ALL_CASES) * 3 - 2)
        self.assertTrue(plan['batch']); self.assertTrue(plan['fullWorkspaceRequested'])
        narrow = ci.selection('all', 'frames', '1.5')
        self.assertEqual(narrow['matrix']['include'], [{'id': 'frames-150', 'case': 'frames', 'scale': 1.5}])
        self.assertFalse(narrow['batch']); self.assertFalse(narrow['fullWorkspaceRequested'])
        for args in [('unknown', '', 'all'), ('filmreview', 'frames', '1'), ('all', '', '1.1')]:
            with self.subTest(args=args), self.assertRaises(ValueError): ci.selection(*args)

    def test_selected_cases_share_the_runtime_without_claiming_full_coverage(self):
        subset = ci.selection('all', 'planning, frames,generationbatch')
        self.assertEqual(subset['cases'], ['planning', 'frames'])
        self.assertEqual([row['id'] for row in subset['matrix']['include']],
                         ['planning-100', 'planning-125', 'planning-150', 'frames-100', 'frames-125', 'frames-150'])
        self.assertTrue(subset['batch'])
        self.assertFalse(subset['fullWorkspaceRequested'])
        for selected in ['planning,', 'frames, frames', 'planning,unknown']:
            with self.subTest(selected=selected), self.assertRaises(ValueError):
                ci.selection('all', selected)
        with self.assertRaises(ValueError):
            ci.selection('all', 'planning,embeddedtools', '1')

    def test_explicit_native_jobs_skip_unchanged_scales_without_claiming_full_coverage(self):
        labels = ['decisions-125', 'planning-100', 'planning-125', 'planning-150']
        plan = ci.selection('all', ','.join(labels))
        self.assertEqual([row['id'] for row in plan['matrix']['include']], labels)
        self.assertEqual(plan['cases'], ['decisions', 'planning'])
        self.assertFalse(plan['batch'])
        self.assertFalse(plan['fullWorkspaceRequested'])
        for args in [('all', 'decisions-125', '1.25'), ('all', 'decisions-125,decisions-125'),
                     ('planning', 'decisions-125'), ('all', 'planning,decisions-125'),
                     ('all', 'embeddedtools-100'), ('all', 'generationbatch-150'), ('all', 'planning-120')]:
            with self.subTest(args=args), self.assertRaises(ValueError):
                ci.selection(*args)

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

    def test_runtime_transfer_requires_server_digest_before_extracting(self):
        payload = self.runtime_zip()
        with patch.dict(os.environ, {'GH_TOKEN': 'fixture-token'}), patch.object(ci.urllib.request, 'build_opener') as opener:
            opener.return_value.open.return_value = io.BytesIO(payload + b'changed')
            destination = self.root / 'runtime'
            with self.assertRaisesRegex(ValueError, 'digest'):
                ci.download_runtime(self.identity_file, destination)
            self.assertEqual(list(destination.iterdir()), [])

    def test_signed_artifact_redirect_never_receives_github_credentials(self):
        payload = self.runtime_zip()
        location = 'https://artifact.example.invalid/bytes?signature=fixture'
        redirect = urllib.error.HTTPError('https://api.github.com/artifact', 302, 'redirect',
                                         {'Location': location}, io.BytesIO())
        with patch.dict(os.environ, {'GH_TOKEN': 'fixture-token'}), \
             patch.object(ci.urllib.request, 'build_opener') as opener, \
             patch.object(ci.urllib.request, 'urlopen', return_value=io.BytesIO(payload)) as blob:
            opener.return_value.open.side_effect = redirect
            ci.download_runtime(self.identity_file, self.root / 'runtime')
            request = opener.return_value.open.call_args.args[0]
            self.assertEqual(request.get_header('Authorization'), 'Bearer fixture-token')
            blob.assert_called_once_with(location, timeout=120)
        self.assertEqual((self.root / 'runtime/workspace-ui.tar.gz').read_bytes(), b'workspace-ui.tar.gz')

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
        runtime = self.root / 'runtime'; runtime.mkdir()
        archive = runtime / 'workspace-ui.tar.gz'; archive.write_bytes(b'exact-app')
        self.identity['archiveSHA256'] = ci.sha(archive)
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
        plan_file = self.root / 'plan.json'; plan_file.write_text(json.dumps(ci.selection('all', 'cards', '1')))
        self.identity['planSHA256'] = ci.sha(plan_file)
        self.identity_file.write_text(json.dumps(self.identity))
        artifacts = self.root / 'artifacts'; artifacts.mkdir()
        for attempt, completed in ((1, True), (2, False)):
            evidence = self.root / ('attempt-' + str(attempt)); self.cards(evidence, completed=completed)
            with patch.dict(os.environ, {'GITHUB_RUN_ATTEMPT': str(attempt)}):
                ci.archive_evidence(evidence, self.identity_file, 'cards', 1,
                                    artifacts / ('native-evidence-cards-100-a' + str(attempt)))
        self.assertEqual(ci.summarize(artifacts, self.root / 'summary', plan_file, self.identity_file, ci.sha(self.identity_file)), 1)
        report = json.loads((self.root / 'summary/result.json').read_text())
        self.assertFalse(report['completed']); self.assertFalse(report['fullWorkspaceAcceptance'])
        self.assertEqual(report['results'][0]['originAttempt'], 2)
        empty = self.root / 'empty'; empty.mkdir()
        self.assertEqual(ci.summarize(empty, self.root / 'missing-summary', plan_file, self.identity_file, ci.sha(self.identity_file)), 1)

    def test_summary_refuses_a_narrowed_plan_or_replaced_identity(self):
        plan = self.root / 'plan.json'; plan.write_text(json.dumps(ci.selection('all')))
        self.identity['planSHA256'] = ci.sha(plan)
        self.identity_file.write_text(json.dumps(self.identity))
        expected = ci.sha(self.identity_file)
        plan.write_text(json.dumps(ci.selection('all', 'cards', '1')))
        with self.assertRaisesRegex(ValueError, 'plan changed'):
            ci.summarize(self.root, self.root / 'summary', plan, self.identity_file, expected)
        self.identity_file.write_text(json.dumps({**self.identity, 'planSHA256': ci.sha(plan)}))
        with self.assertRaisesRegex(ValueError, 'identity changed'):
            ci.summarize(self.root, self.root / 'summary', plan, self.identity_file, expected)

    def test_remote_summary_checks_latest_job_and_releases_each_extracted_tree(self):
        plan = self.root / 'plan.json'; plan.write_text(json.dumps(ci.selection('all', 'cards', '1')))
        self.identity['planSHA256'] = ci.sha(plan)
        self.identity_file.write_text(json.dumps(self.identity))
        evidence = self.root / 'case'; self.cards(evidence)
        publication = self.root / 'publication'
        ci.archive_evidence(evidence, self.identity_file, 'cards', 1, publication)
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, 'w') as bundle:
            for path in publication.iterdir(): bundle.writestr(path.name, path.read_bytes())
        payload = stream.getvalue()
        artifact = {'id': 3, 'name': 'native-evidence-cards-100-a2', 'expired': False,
                    'workflow_run': {'id': 77, 'head_sha': self.identity['sourceSHA']},
                    'digest': 'sha256:' + hashlib.sha256(payload).hexdigest()}
        job = {'id': 99, 'name': 'workspace-ui-acceptance / Native cards-100', 'run_id': 77, 'run_attempt': 2,
               'head_sha': self.identity['sourceSHA'], 'status': 'completed', 'conclusion': 'success'}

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
            job['conclusion'] = 'failure'
            self.assertEqual(ci.summarize(self.root, self.root / 'failed-job', plan, self.identity_file,
                                          ci.sha(self.identity_file), remote=True), 1)

    def test_newer_failed_job_without_an_artifact_overrides_prior_success(self):
        plan = self.root / 'plan.json'; plan.write_text(json.dumps(ci.selection('all', 'cards', '1')))
        self.identity['planSHA256'] = ci.sha(plan)
        self.identity_file.write_text(json.dumps(self.identity))
        artifact = {'name': 'native-evidence-cards-100-a1'}
        def response(path):
            if '/artifacts?' in path: return {'artifacts': [artifact]}
            attempt = 2 if '/attempts/2/' in path else 1
            return {'jobs': [{'name': 'Native cards-100', 'id': attempt, 'run_id': 77, 'run_attempt': attempt,
                             'head_sha': self.identity['sourceSHA'], 'status': 'completed',
                             'conclusion': 'failure' if attempt == 2 else 'success'}]}
        with patch.object(ci, 'api', side_effect=response), patch.object(ci, 'download_artifact') as download:
            self.assertEqual(ci.summarize(self.root, self.root / 'remote', plan, self.identity_file,
                                          ci.sha(self.identity_file), remote=True), 1)
            download.assert_not_called()

    def test_failed_only_resume_preserves_the_actual_older_success_attempt(self):
        plan = self.root / 'plan.json'; plan.write_text(json.dumps(ci.selection('all', 'cards', '1')))
        self.identity['planSHA256'] = ci.sha(plan)
        self.identity_file.write_text(json.dumps(self.identity))
        evidence = self.root / 'case'; self.cards(evidence)
        publication = self.root / 'publication'
        with patch.dict(os.environ, {'GITHUB_RUN_ATTEMPT': '1'}):
            ci.archive_evidence(evidence, self.identity_file, 'cards', 1, publication)
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, 'w') as bundle:
            for path in publication.iterdir(): bundle.writestr(path.name, path.read_bytes())
        payload = stream.getvalue()
        artifact = {'id': 3, 'name': 'native-evidence-cards-100-a1', 'expired': False,
                    'workflow_run': {'id': 77, 'head_sha': self.identity['sourceSHA']},
                    'digest': 'sha256:' + hashlib.sha256(payload).hexdigest()}
        job = {'id': 99, 'name': 'workspace-ui-acceptance / Native cards-100', 'run_id': 77, 'run_attempt': 1,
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

    def test_later_listing_of_old_job_cannot_hide_newer_failure(self):
        old = {'id': 99, 'name': 'Native cards-100', 'run_attempt': 1, 'conclusion': 'success'}
        failed = {**old, 'id': 100, 'run_attempt': 2, 'conclusion': 'failure'}
        def response(path):
            return {'jobs': [failed if '/attempts/2/' in path else old]}
        with patch.dict(os.environ, {'GITHUB_RUN_ATTEMPT': '3'}), patch.object(ci, 'api', side_effect=response):
            self.assertEqual(ci.latest_native_jobs({('cards', 1)})[('cards', 1)], (2, failed))

    def test_job_origin_is_strict_and_cannot_claim_a_future_attempt(self):
        for origin in (None, False, 0, -1, 1.0, '1', 2):
            job = {'id': 99, 'name': 'Native cards-100', 'run_attempt': origin}
            with self.subTest(origin=origin), patch.object(ci, 'api', return_value={'jobs': [job]}), \
                 self.assertRaisesRegex(ValueError, 'invalid origin'):
                ci.latest_native_jobs({('cards', 1)})

    def test_one_origin_attempt_cannot_acquire_a_different_job_identity(self):
        def response(path):
            return {'jobs': [{'id': 99 if '/attempts/1/' in path else 100,
                             'name': 'Native cards-100', 'run_attempt': 1}]}
        with patch.object(ci, 'api', side_effect=response), self.assertRaisesRegex(ValueError, 'Conflicting'):
            ci.latest_native_jobs({('cards', 1)})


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

    def planning_rows(self):
        from test_artifact_document_evidence import fixture
        directory = "scale-150-artifact-document"
        document = fixture(self.root / directory)
        names = ("script", "missing-sketch", "sketches", "animatic", "approval-with-activity", "shot-planning")
        return [{"event": "production-planning", "scale": 1.5, "workflow": "core.production.v2",
                 "artifactDirectory": directory, "artifactDocument": document,
                 **dict.fromkeys(("actualToolWriters", "nativeScriptEdit", "missingSketchBlocked", "nativeSketchAssignment",
                     "animaticPlayedAndPaused", "activityDoesNotCoverApproval", "nativeApprovalAdvancedPhase", "shotIDsPreserved"), True),
                 "scriptRevision": 2, "storyboardFingerprint": "board1", "assignedSketchSHA256": "1" * 64,
                 "shownSketchSHA256": "1" * 64, "playedTick": 12, "pausedTick": 12,
                 "approvalFrame": {"x": 10, "y": 10, "width": 80, "height": 20},
                 "activityFrame": {"x": 100, "y": 10, "width": 200, "height": 300},
                 "phaseAfterApproval": "shot_planning",
                 "approvedPhases": ["project_init", "brief", "production_design", "treatment", "script", "storyboard"],
                 "generatedSketchesTested": False,
                 "screenshots": [self.image(f"scale-150-planning-{name}.png") for name in names]},
                self.legacy_location_row(), self.completed("planning")]

    def legacy_location_row(self):
        mappings = []
        for location, count in [("main_street", 9), ("sheriff_office", 9), ("desert_cliff", 8)]:
            settings = [f"{location}_angle_{number}" for number in range(1, count + 1)]
            mappings.append({"location": location, "settings": settings,
                "recognizedText": "Storyboard settings " + " ".join(settings),
                "frame": {"x": 270, "y": 100, "width": 340, "height": 200}})
        return {"event": "legacy-location-mapping", "scale": 1.5,
            "viewport": {"x": 0, "y": 0, "width": 960, "height": 640}, "writer": "write_bible",
            "nativeApproval": "pipeline.overview.approve.bible", "renderedMappings": mappings,
            "storyboardSHA256Before": "2" * 64, "storyboardSHA256After": "2" * 64,
            "storyboardApprovalUnchanged": True, "bothSideColumnsOpen": True, "nextPhase": "shotlist",
            "legacyPackGateExercised": False,
            "screenshots": [self.image(f"scale-150-legacy-locations-{location}.png")
                for location in ("main_street", "sheriff_office", "desert_cliff")]}


    def test_planning_requires_recorded_edit_sketch_playback_and_approval(self):
        def change(key, value):
            return lambda changed: changed[0].__setitem__(key, value)
        self.assert_defects("planning", self.planning_rows(), {
            "script revision not published": change("scriptRevision", 1),
            "other sketch shown": change("shownSketchSHA256", "2" * 64),
            "Animatic never advanced": change("playedTick", 0),
            "activity covers approval": change("activityFrame", {"x": 50, "y": 0, "width": 200, "height": 300}),
            "approval did not advance": change("phaseAfterApproval", "storyboard"),
            "approval history differs": change("approvedPhases", ["project_init", "brief", "script", "storyboard"]),
        })

    def test_planning_requires_rendered_legacy_mapping_and_unchanged_approved_board(self):
        def change(key, value):
            return lambda changed: changed[1].__setitem__(key, value)
        self.assert_defects("planning", self.planning_rows(), {
            "mapping receipt missing": lambda changed: changed.pop(1),
            "mapping label not rendered": change("renderedMappings", []),
            "last setting not rendered": lambda changed: changed[1]["renderedMappings"][2].__setitem__(
                "recognizedText", "Storyboard settings desert_cliff_angle_1"),
            "mapping did not retain all 26 settings": lambda changed: changed[1]["renderedMappings"][1]["settings"].pop(),
            "approved bytes changed": change("storyboardSHA256After", "3" * 64),
            "approval rewound": change("storyboardApprovalUnchanged", False),
            "References did not advance": change("nextPhase", "bible"),
            "minimum viewport not used": change("viewport", {"width": 1380, "height": 950}),
            "side column hidden": change("bothSideColumnsOpen", False),
            "unperformed old pack load claimed": change("legacyPackGateExercised", True),
            "screenshot missing": lambda changed: changed[1]["screenshots"].pop(),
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
