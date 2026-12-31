import contextlib
import copy
from contextlib import chdir
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import warnings
import zipfile

import yaml

import candidate_seal
import release_checkpoint as checkpoint
from test_release_workflow import APP_VERSION, active_publication_steps, condition_enabled


ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github/workflows/release.yml"
SOURCE = "a" * 40
UUID = "12345678-1234-1234-1234-123456789abc"


class ReleaseRecoveryTests(unittest.TestCase):
    def native_checkpoint_fixture(self, root):
        scratch = root / 'scratch'
        binary = scratch / 'arm64-apple-macosx/release'
        binary.mkdir(parents=True)
        for name in ('NexGenVideoAppKitTestHost', 'NexGenVideoTests.xctest/Contents/MacOS/NexGenVideoTests'):
            path = binary / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(name.encode())
        proof = {'passed': True, 'platform': 'darwin', 'machine': 'arm64', 'version': '3.13.9 test',
                 'executable': checkpoint.sys.executable,
                 'interfaces': dict.fromkeys(('waitid', 'P_PID', 'WEXITED', 'WNOHANG', 'WNOWAIT',
                                             'CLD_EXITED', 'CLD_KILLED', 'CLD_DUMPED'), True)}
        (root / 'native-test-python.json').write_text(json.dumps(proof))
        environment = {'GITHUB_REPOSITORY': checkpoint.REPOSITORY, 'GITHUB_ACTIONS': 'true',
                       'GITHUB_JOB': 'release-tests', 'GITHUB_RUN_ATTEMPT': '1', 'GITHUB_RUN_ID': '123',
                       'GITHUB_SHA': SOURCE, 'RUNNER_TEMP': str(root), 'GITHUB_ENV': str(root / 'environment')}
        def output(command, **kwargs):
            if command[:2] == ['xcrun', 'dwarfdump']: return 'UUID: ' + UUID
            if command[:3] == ['git', 'diff', '--no-renames']: return 'Sources/NexGenVideo/Resources/Info.plist\n'
            if command == ['git', 'rev-parse', 'HEAD']: return SOURCE + '\n'
            if command[:2] == ['git', 'rev-parse']: return 'b' * 40 + '\n'
            raise AssertionError(command)
        return scratch, binary, proof, environment, output

    def test_cancelled_compiler_uses_the_same_job_plan_without_reopening_swiftpm(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scratch, binary, _, environment, output = self.native_checkpoint_fixture(root)
            saved = root / 'checkpoints'
            query = subprocess.CompletedProcess([], 0, str(binary) + '\n', '')
            with patch.dict(os.environ, environment), patch.object(checkpoint.sys, 'platform', 'darwin'), chdir(ROOT), \
                    patch.object(checkpoint.subprocess, 'run', return_value=query) as swift, \
                    patch.object(checkpoint.subprocess, 'check_output', side_effect=output):
                checkpoint.native_test_products(saved, scratch, '/cache', 'plan')
                swift.reset_mock()
                with patch.dict(os.environ, NGV_RELEASE_TEST_PRODUCTS_ROOT=str(binary.resolve())):
                    checkpoint.native_test_products(saved, scratch, '/cache', 'available')
                swift.assert_not_called()
                self.assertTrue(json.loads((saved / 'available-manifest.json').read_bytes())['images'])
                with patch.dict(os.environ, NGV_RELEASE_TEST_PRODUCTS_ROOT=str(root)), self.assertRaises(ValueError):
                    checkpoint.native_test_products(saved, scratch, '/cache', 'available')

    def test_native_compiler_archive_precedes_runtime_and_requires_both_images(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scratch, binary, proof, environment, output = self.native_checkpoint_fixture(root)
            saved = root / 'checkpoints'
            def archive(*command):
                self.assertEqual(command[:4], ('ditto', '-c', '-k', '--keepParent'))
                self.assertEqual(Path(command[4]), binary)
                Path(command[5]).write_bytes(b'exact-archive')
            query = subprocess.CompletedProcess([], 0, str(binary) + '\n', '')
            with patch.dict(os.environ, environment), patch.object(checkpoint.sys, 'platform', 'darwin'), chdir(ROOT), \
                    patch.object(checkpoint.subprocess, 'run', return_value=query), \
                    patch.object(checkpoint.subprocess, 'check_output', side_effect=output), patch.object(checkpoint, 'run', side_effect=archive):
                checkpoint.native_test_products(saved, scratch, '/cache', 'compiler')
                manifest = json.loads((saved / 'compiler-manifest.json').read_text())
                self.assertEqual(len(manifest['images']), 2)
                self.assertFalse(manifest['runtimeReady'])
                self.assertEqual(manifest['sourceSHA'], SOURCE)
                self.assertEqual(json.loads((saved / 'compiler-archive.json').read_text())['sha256'],
                                 checkpoint.checksum(saved / 'compiler-products.zip'))
                with self.assertRaises(ValueError): checkpoint.native_test_products(saved, scratch, '/cache', 'runtime')
                (saved / 'compiler-upload.json').write_text('{}')
                checkpoint.native_test_products(saved, scratch, '/cache', 'runtime')
                self.assertTrue(json.loads((saved / 'runtime-manifest.json').read_text())['runtimeReady'])
                (binary / 'NexGenVideoAppKitTestHost').unlink()
                with self.assertRaises(ValueError): checkpoint.native_test_products(saved, scratch, '/cache', 'compiler')

    def test_native_checkpoint_rejects_bad_python_foreign_source_and_escaped_paths(self):
        for change in ('python', 'source', 'path', 'attempt'):
            with self.subTest(change=change), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                scratch, binary, proof, environment, output = self.native_checkpoint_fixture(root)
                if change == 'python':
                    proof['interfaces']['WNOWAIT'] = False
                    (root / 'native-test-python.json').write_text(json.dumps(proof))
                def changed_output(command, **kwargs):
                    return 'c' * 40 if change == 'source' and command == ['git', 'rev-parse', 'HEAD'] else output(command, **kwargs)
                query = subprocess.CompletedProcess([], 0, str(binary) + '\n', '')
                with patch.dict(os.environ, environment), patch.object(checkpoint.sys, 'platform', 'darwin'), chdir(ROOT), \
                        patch.object(checkpoint.subprocess, 'run', return_value=query), \
                        patch.object(checkpoint.subprocess, 'check_output', side_effect=changed_output):
                    selected = root.parent / 'foreign-checkpoint' if change == 'path' else root / 'checkpoints'
                    if change == 'attempt':
                        checkpoint.native_test_products(selected, scratch, '/cache', 'plan')
                        os.environ['GITHUB_RUN_ATTEMPT'] = '2'
                    with self.assertRaises(ValueError):
                        checkpoint.native_test_products(selected, scratch, '/cache', 'available' if change == 'attempt' else 'plan')

    def test_compiler_upload_requires_exact_execution_identity_and_digest(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            _, _, _, environment, _ = self.native_checkpoint_fixture(root)
            (root / 'compiler-archive.json').write_text(json.dumps({'sourceSHA': SOURCE, 'runID': '123'}))
            artifact = {'id': 7, 'digest': 'sha256:' + 'd' * 64, 'name': 'release-test-compiler-products-123-a1',
                        'workflow_run': {'id': 123, 'head_sha': SOURCE}, 'expired': False}
            for change in (None, 'digest', 'source', 'expired'):
                changed = copy.deepcopy(artifact)
                if change == 'digest': changed['digest'] = 'sha256:' + 'e' * 64
                if change == 'source': changed['workflow_run']['head_sha'] = 'f' * 40
                if change == 'expired': changed['expired'] = True
                with self.subTest(change=change), patch.dict(os.environ, environment), \
                        patch.object(checkpoint.sys, 'platform', 'darwin'), patch.object(checkpoint, 'api', return_value=changed):
                    if change:
                        with self.assertRaises(ValueError): checkpoint.confirm_native_test_products(root, '7', 'd' * 64)
                    else:
                        checkpoint.confirm_native_test_products(root, '7', 'd' * 64)
                        self.assertEqual(json.loads((root / 'compiler-upload.json').read_text())['artifact'], artifact)

    def test_new_compiler_upload_polls_only_a_temporary_not_found(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            _, _, _, env, _ = self.native_checkpoint_fixture(root)
            (root / 'compiler-archive.json').write_text(json.dumps({'sourceSHA': SOURCE, 'runID': '123'}))
            artifact = {'id': 7, 'digest': 'sha256:' + 'd' * 64, 'name': 'release-test-compiler-products-123-a1',
                        'workflow_run': {'id': 123, 'head_sha': SOURCE}, 'expired': False}
            for status, temporary, count in ((404, True, 2), (404, False, 7), (403, False, 1)):
                errors = [checkpoint.urllib.error.HTTPError('https://api.github.com', status, 'error', {}, None)
                          for _ in range(count)]
                if temporary:
                    errors[-1] = artifact
                with self.subTest(status=status, temporary=temporary), patch.dict(os.environ, env), \
                        patch.object(checkpoint.sys, 'platform', 'darwin'), patch.object(checkpoint.time, 'sleep'), \
                        patch.object(checkpoint, 'api', side_effect=errors) as get:
                    if temporary:
                        checkpoint.confirm_native_test_products(root, '7', 'd' * 64)
                    else:
                        with self.assertRaises(checkpoint.urllib.error.HTTPError):
                            checkpoint.confirm_native_test_products(root, '7', 'd' * 64)
                    self.assertEqual(get.call_count, count)

    def artifact(self, run, name, path, identity=123):
        return {"id": identity, "name": name, "digest": "sha256:" + checkpoint.checksum(path),
                "size_in_bytes": path.stat().st_size, "expired": False,
                "workflow_run": {"id": run["id"], "head_sha": run["head_sha"]},
                "created_at": "2026-11-02T11:00:00Z", "updated_at": "2026-11-02T11:00:01Z",
                "expires_at": "2100-01-01T00:00:00Z"}

    def signed(self, root):
        app = root / "original/NexGenVideo.app"
        (app / "Contents/MacOS").mkdir(parents=True)
        executable = app / "Contents/MacOS/NexGenVideo"
        executable.write_bytes(b"exact-signed-production-app")
        executable.chmod(0o755)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": "1.8.0",
            "CFBundleVersion": "105", "NGVSourceCommit": SOURCE,
            "NGVPluginCatalogURL": "https://example.test/catalog.json"}))
        payload = root / "original"
        with zipfile.ZipFile(payload / "NexGenVideo.zip", "w") as archive:
            for path in sorted(app.rglob("*")):
                archive.write(path, path.relative_to(payload).as_posix())
        for filename, entry in (("plugins.tar.gz", "plugins/musicvideo.ngvpack/pack"),
                                ("symbols.tar.gz", "NexGenVideo.dSYM/Contents/symbols")):
            with tarfile.open(payload / filename, "w:gz") as archive:
                data = b"retained-companion"
                item = tarfile.TarInfo(entry)
                item.size = len(data)
                archive.addfile(item, io.BytesIO(data))
        (payload / "bpy-source-receipt.json").write_text('{"qualified":true}\n')
        manifest = {"schema": "release-signed-input/v1", "repository": checkpoint.REPOSITORY,
                    "sourceSHA": SOURCE, "runID": 123, "attempt": 1,
                    "identity": checkpoint.identity(payload), "appTreeSHA256": checkpoint.tree_digest(app),
                    "nativeEvidence": {"schema": checkpoint.SEALED_TESTS, "sourceSHA": SOURCE, "runID": 123},
                    "notaryMode": "dmg-only",
                    "files": {name: {"bytes": (payload / name).stat().st_size,
                                     "sha256": checkpoint.checksum(payload / name)} for name in checkpoint.FILES}}
        checkpoint.write_signed_manifest(payload / "manifest.json", manifest)
        archive_path = root / "signed.zip"
        with zipfile.ZipFile(archive_path, "w") as archive:
            for name in (*checkpoint.FILES, "manifest.json"):
                archive.write(payload / name, name)
        return manifest, archive_path

    def signer(self, steps=checkpoint.SIGNING_STEPS):
        return {"name": "release", "head_sha": SOURCE, "run_id": 123, "run_attempt": 1, "status": "completed", "conclusion": "failure",
                "labels": ["macrunner"], "started_at": "2026-11-02T10:00:00Z", "completed_at": "2026-11-02T12:00:00Z",
                "steps": [{"name": name, "conclusion": "success"} for name in steps]}

    def restore_fixture(self, root, manifest, archive):
        binding = root / "binding"
        binding.mkdir()
        artifact = self.artifact({"id": 123, "head_sha": SOURCE}, "signed", archive)
        checkpoint.write(binding / "binding.json", {"schema": "release-signed-binding/v1", "sourceSHA": SOURCE,
            "producer": {"id": 123}, "artifact": artifact, "manifest": manifest})
        return binding

    def fake_mac(self, *args):
        if args[0] == "/usr/bin/ditto":
            with zipfile.ZipFile(args[-2]) as archive:
                archive.extractall(args[-1])
                for item in archive.infolist():
                    mode = stat.S_IMODE(item.external_attr >> 16)
                    if mode:
                        (Path(args[-1]) / item.filename).chmod(mode)
        else:
            self.assertEqual(args[:3], ("codesign", "--verify", "--strict"))

    def notary_run(self, root, run_id, context, app_tree, dmg, plugins, restored=False):
        root.mkdir()
        run = {"id": run_id, "head_sha": SOURCE, "repository": {"full_name": checkpoint.REPOSITORY},
               "path": ".github/workflows/release.yml", "event": "workflow_dispatch", "run_attempt": 1,
               "actor": {"login": "iret77"}, "status": "completed", "conclusion": "failure"}
        job = {"name": "release", "head_sha": SOURCE, "run_id": run_id, "run_attempt": 1,
               "labels": ["macrunner"], "status": "completed", "conclusion": "failure",
               "started_at": "2026-11-02T10:00:00Z", "completed_at": "2026-11-02T12:00:00Z",
               "steps": [{"name": name, "conclusion": result} for name, result in (
                   ("Build and sign DMG", "skipped" if restored else "success"),
                   ("Restore saved notarization and DMG", "success" if restored else "skipped"),
                   ("Record DMG before notarization", "success"), ("Retain DMG before notarization", "success"))]}
        state = root / "state.zip"
        digest = checkpoint.checksum(dmg)
        with zipfile.ZipFile(state, "w") as archive:
            archive.writestr("context.json", json.dumps(context))
            archive.writestr(digest + ".json", json.dumps({"schema": "release-notary/v1", "sourceSHA": SOURCE,
                              "sha256": digest, "submissionID": UUID}))
        payload = root / "dmg.zip"
        manifest = {"schema": "release-dmg-checkpoint/v1", "context": context, "appTreeSHA256": app_tree,
                    "files": {name: {"bytes": path.stat().st_size, "sha256": checkpoint.checksum(path)}
                              for name, path in (("NexGenVideo.dmg", dmg), ("plugins.tar.gz", plugins))}}
        with zipfile.ZipFile(payload, "w") as archive:
            archive.writestr("dmg-checkpoint.json", json.dumps(manifest))
            archive.write(dmg, "NexGenVideo.dmg")
            archive.write(plugins, "plugins.tar.gz")
        state_item = self.artifact(run, "release-notary-state-" + SOURCE, state, run_id * 10)
        dmg_item = self.artifact(run, "release-dmg-input-" + SOURCE, payload, run_id * 10 + 1)
        responses = {f"actions/runs/{run_id}": run,
            f"actions/runs/{run_id}/attempts/1/jobs?per_page=100": {"total_count": 1, "jobs": [job]},
            f"actions/runs/{run_id}/artifacts?per_page=100": {"total_count": 2, "artifacts": [state_item, dmg_item]},
            f"actions/artifacts/{state_item['id']}": state_item, f"actions/artifacts/{dmg_item['id']}": dmg_item}
        sources = {state_item["id"]: state, dmg_item["id"]: payload}
        return responses, sources, job

    def test_signed_input_roundtrips_exact_bytes(self):
        with tempfile.TemporaryDirectory() as directory, self.passed_tests():
            root = Path(directory)
            manifest, archive = self.signed(root)
            manifest_path = root / "original/manifest.json"
            proof = root / "proof.zip"
            with zipfile.ZipFile(proof, "w", compression=zipfile.ZIP_DEFLATED) as zipped:
                zipped.write(manifest_path, "manifest.json")
            producer = {"id": 123, "head_sha": SOURCE, "repository": {"full_name": checkpoint.REPOSITORY},
                        "path": ".github/workflows/release.yml", "event": "workflow_dispatch", "run_attempt": 1,
                        "actor": {"login": "iret77"}, "status": "completed"}
            prefix = "release-signed-input-" + SOURCE
            payload_item = self.artifact(producer, prefix, archive, 100)
            proof_item = self.artifact(producer, prefix + "-proof", proof, 101)
            responses = {"actions/runs/123": producer,
                "actions/runs/123/attempts/1/jobs?per_page=100": {"total_count": 1, "jobs": [self.signer()]},
                "actions/runs/123/artifacts?per_page=100": {"total_count": 2, "artifacts": [payload_item, proof_item]},
                "actions/artifacts/100": payload_item, "actions/artifacts/101": proof_item}
            binding = root / "binding"
            with patch.dict(os.environ, GITHUB_SHA=SOURCE, GITHUB_REPOSITORY=checkpoint.REPOSITORY, GITHUB_RUN_ID="456"), \
                    patch.object(checkpoint, "api", side_effect=responses.__getitem__), \
                    patch.object(checkpoint, "download", side_effect=lambda item, destination: shutil.copyfile(proof, destination)):
                checkpoint.prepare(123, binding)
            self.assertEqual(json.loads((binding / "binding.json").read_text())["manifest"], manifest)
            environment = dict(GITHUB_SHA=SOURCE, REL_VERSION="1.8.0", GITHUB_ENV=str(root / "env"),
                               PLUGIN_CATALOG_URL="https://example.test/catalog.json",
                               GITHUB_RUN_ID="456", NOTARY_STATE_DIR=str(root / "notary"))
            with chdir(root), patch.dict(os.environ, environment), patch.object(checkpoint, "run", side_effect=self.fake_mac) as commands, \
                    patch.object(checkpoint, "download", side_effect=lambda item, destination: shutil.copyfile(archive, destination)):
                checkpoint.restore(binding)
            self.assertEqual((root / ".build/NexGenVideo.zip").read_bytes(), (root / "original/NexGenVideo.zip").read_bytes())
            self.assertEqual(checkpoint.tree_digest(root / ".build/NexGenVideo.app"), manifest["appTreeSHA256"])
            self.assertEqual((root / ".build/plugins/musicvideo.ngvpack/pack").read_bytes(), b"retained-companion")
            self.assertIn("BUILD_NUMBER=105\n", (root / "env").read_text())
            self.assertEqual(json.loads((root / "notary/context.json").read_text())["buildRunID"], 123)
            self.assertFalse(any(call.args[0] == "swift" for call in commands.call_args_list))

    def test_signed_manifest_writer_and_reader_reject_oversized_or_duplicate_records(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            oversized = {"evidence": "e" * (16 * 1024**2)}
            path = root / "manifest.json"
            with self.assertRaises(ValueError):
                checkpoint.write_signed_manifest(path, oversized)
            self.assertFalse(path.exists())
            for records in ([json.dumps(oversized)], ["{}", "{}"]):
                with self.subTest(recordCount=len(records)), io.BytesIO() as data:
                    with warnings.catch_warnings():
                        warnings.simplefilter("ignore", UserWarning)
                        with zipfile.ZipFile(data, "w", compression=zipfile.ZIP_DEFLATED) as archive:
                            for raw in records:
                                archive.writestr("manifest.json", raw)
                    with zipfile.ZipFile(data) as archive:
                        with self.assertRaises(ValueError):
                            checkpoint.signed_manifest_bytes(archive)

    def test_signed_input_rejects_foreign_source_or_producer(self):
        with tempfile.TemporaryDirectory() as directory, self.passed_tests():
            root = Path(directory)
            manifest, archive = self.signed(root)
            checkpoint.verify_manifest(manifest, SOURCE, 123, 1)
            for key, value in (("sourceSHA", "b" * 40), ("runID", 999), ("attempt", 2), ("repository", "other/repo")):
                with self.subTest(key=key), self.assertRaises(ValueError):
                    checkpoint.verify_manifest(dict(manifest, **{key: value}), SOURCE, 123, 1)
            run = {"id": 123, "head_sha": SOURCE, "repository": {"full_name": checkpoint.REPOSITORY},
                   "path": ".github/workflows/release.yml", "event": "workflow_dispatch", "run_attempt": 1,
                   "actor": {"login": "iret77"}, "status": "completed"}
            with patch.dict(os.environ, GITHUB_SHA=SOURCE, GITHUB_REPOSITORY=checkpoint.REPOSITORY, GITHUB_RUN_ID="456"):
                for key, value in (("head_sha", "b" * 40), ("path", "ci.yml"), ("run_attempt", 2), ("status", "in_progress")):
                    with self.subTest(key=key), patch.object(checkpoint, "api", return_value=dict(run, **{key: value})), \
                            self.assertRaises(ValueError):
                        checkpoint.prepare(123, root / key)
                prefix = "release-signed-input-" + SOURCE
                proof = root / "proof.zip"
                with zipfile.ZipFile(proof, "w") as zipped:
                    zipped.writestr("manifest.json", json.dumps(manifest))
                payload_item = self.artifact(run, prefix, archive, 100)
                proof_item = self.artifact(run, prefix + "-proof", proof, 101)
                job = self.signer()
                responses = {"actions/runs/123": run, "actions/runs/123/attempts/1/jobs?per_page=100": {"total_count": 1, "jobs": [job]},
                    "actions/runs/123/artifacts?per_page=100": {"total_count": 2, "artifacts": [payload_item, proof_item]},
                    "actions/artifacts/100": payload_item, "actions/artifacts/101": proof_item}
                with patch.object(checkpoint, "api", side_effect=responses.__getitem__), \
                        patch.object(checkpoint, "download", side_effect=lambda item, destination: shutil.copyfile(proof, destination)):
                    checkpoint.prepare(123, root / "prepared")
                    recorded = json.loads((root / "prepared/binding.json").read_text())
                    self.assertEqual(recorded["artifact"], payload_item)
                    self.assertEqual(recorded["manifest"], manifest)
                    job["steps"][0]["conclusion"] = "failure"
                    with self.assertRaises(ValueError): checkpoint.prepare(123, root / "failed-signing")
                    job["steps"][0]["conclusion"] = "success"
                state = root / "notary-state.zip"
                context = {"schema": "release-notary-context/v1", "repository": checkpoint.REPOSITORY,
                           "sourceSHA": SOURCE, "runID": 123, "buildRunID": 123}
                journal = {"schema": "release-notary/v1", "sourceSHA": SOURCE, "sha256": "c" * 64, "submissionID": UUID}
                sources = {100: archive, 101: proof, 102: state}
                for with_journal in (False, True):
                    with zipfile.ZipFile(state, "w") as zipped:
                        zipped.writestr("context.json", json.dumps(context))
                        if with_journal: zipped.writestr("c" * 64 + ".json", json.dumps(journal))
                    item = self.artifact(run, "release-notary-state-" + SOURCE, state, 102)
                    responses["actions/runs/123/artifacts?per_page=100"] = {"total_count": 3,
                        "artifacts": [payload_item, proof_item, item]}
                    responses["actions/artifacts/102"] = item
                    target = root / ("journal-present" if with_journal else "context-only")
                    with patch.object(checkpoint, "api", side_effect=responses.__getitem__), \
                            patch.object(checkpoint, "download", side_effect=lambda item, destination: shutil.copyfile(sources[item["id"]], destination)):
                        if with_journal:
                            with self.assertRaisesRegex(ValueError, "notary_progress_run_id"): checkpoint.prepare(123, target)
                            self.assertFalse((target / "binding.json").exists())
                            saved = root / "saved-notary"
                            saved.mkdir()
                            shutil.copyfile(state, saved / "state.zip")
                            checkpoint.write(saved / "notary-binding.json", {"schema": "release-notary-binding/v1",
                                "context": context, "producer": {"id": 123}, "stateArtifact": item})
                            with patch.dict(os.environ, RELEASE_NOTARY_BINDING=str(saved)):
                                checkpoint.prepare(123, root / "verified-notary")
                        else:
                            checkpoint.prepare(123, target)
                            self.assertTrue((target / "binding.json").exists())
                            job["steps"].append({"name": "Submit App notarization exactly once", "conclusion": "cancelled"})
                            with self.assertRaisesRegex(ValueError, "outcome is unknown"):
                                checkpoint.prepare(123, root / "unresolved-context-only")
                            job["steps"].pop()

    def test_signed_input_rejects_modified_or_escaping_payload(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest, archive = self.signed(root)
            binding = self.restore_fixture(root, manifest, archive)
            archive.write_bytes(archive.read_bytes() + b"tampered")
            with patch.dict(os.environ, GITHUB_SHA=SOURCE), \
                    patch.object(checkpoint, "download", side_effect=lambda item, destination: shutil.copyfile(archive, destination)), \
                    patch.object(checkpoint, "run") as commands, self.assertRaises(ValueError):
                checkpoint.restore(binding)
            commands.assert_not_called()
            for index, name in enumerate(("../outside", "/absolute", "other.app/file")):
                path = root / f"escape{index}.zip"
                with zipfile.ZipFile(path, "w") as zipped: zipped.writestr(name, b"bad")
                with self.subTest(name=name), self.assertRaises(ValueError): checkpoint.validate_app_zip(path)
            path = root / "link.zip"
            with zipfile.ZipFile(path, "w") as zipped:
                link = zipfile.ZipInfo("NexGenVideo.app/Contents/link")
                link.external_attr = (stat.S_IFLNK | 0o777) << 16
                zipped.writestr(link, "../../../outside")
            with self.assertRaises(ValueError): checkpoint.validate_app_zip(path)
            path = root / "escape.tar.gz"
            with tarfile.open(path, "w:gz") as tar:
                item = tarfile.TarInfo("../outside")
                item.size = 3
                tar.addfile(item, io.BytesIO(b"bad"))
            with self.assertRaises(ValueError): checkpoint.extract_tar(path, root, {"plugins"})
            for index, kind in enumerate((tarfile.SYMTYPE, tarfile.LNKTYPE)):
                path = root / f"tar-link{index}.tar.gz"
                with tarfile.open(path, "w:gz") as tar:
                    item = tarfile.TarInfo("plugins/escape")
                    item.type = kind
                    item.linkname = "../NexGenVideo.app" if kind == tarfile.SYMTYPE else "NexGenVideo.app/Contents/Info.plist"
                    tar.addfile(item)
                with self.subTest(kind=kind), self.assertRaises(ValueError):
                    checkpoint.extract_tar(path, root, {"plugins"})
            self.assertFalse((root / "outside").exists())

    def test_resume_keeps_completed_build_and_tests(self):
        workflow = yaml.safe_load(WORKFLOW.read_text())
        jobs = workflow["jobs"]
        self.assertEqual(jobs["release"]["needs"], "release-gate")
        self.assertIn("needs.release-gate.outputs.pipeline == 'parallel'", jobs["release-tests"]["if"])
        gate = {step.get("name"): step for step in jobs["release-gate"]["steps"]}["Select the candidate pipeline"]
        for signed, notary, retained, pipeline in (("", "", "", "parallel"), ("12", "", "", "legacy"), ("", "34", "", "legacy"),
                                                   ("", "", "56", "parallel")):
            with self.subTest(signed=signed, notary=notary, retained=retained), tempfile.TemporaryDirectory() as directory:
                output = Path(directory) / "output"
                subprocess.run(["bash", "-euo", "pipefail", "-c", gate["run"]], check=True, stdin=subprocess.DEVNULL,
                               timeout=10, env=dict(os.environ, SIGNED_BUILD_RUN=signed, NOTARY_PROGRESS_RUN=notary, NOTARIZE_APP_SEPARATELY="false",
                                                    GITHUB_OUTPUT=str(output)))
                self.assertEqual(output.read_text(), "pipeline=" + pipeline + "\n")
                continuation = pipeline == "legacy"
                builders = [name for name in ("release-tests", "release") for step in jobs[name]["steps"]
                            if step.get("name") == "Build file dialog XCTest"
                            and all(condition_enabled(condition, True, True, continuation=continuation, internal_image_only=True,
                                                      signed_run=signed, notary_run=notary, test_run=retained,
                                                      proof="a" * 64 if retained else "") for condition in (jobs[name]["if"], step["if"]))]
                self.assertEqual(builders, ["release" if continuation or retained else "release-tests"])
        steps = {step.get("name"): step for step in jobs["release-tests"]["steps"]}
        for name in ("Build the exact release test configuration", "Stage release test runtime inputs",
                     "Test the exact release configuration"):
            self.assertNotIn("if", steps[name])
        self.assertNotIn("notarize", "\n".join(step.get("run", "") for step in steps.values()).lower())
        packaging = "\n".join(step.get("run", "") for step in jobs["release"]["steps"])
        self.assertNotIn("swift build", packaging)
        self.assertNotIn("run_macos_tests.py", packaging)
        self.assertIn("release_checkpoint.py restore", packaging)
        bundle = (ROOT / "scripts/bundle.sh").read_text()
        phase_exit = bundle.index('if [ "$MODE" = "notarize-app" ] ||')
        self.assertLess(phase_exit, bundle.index('swift build', phase_exit))
        self.assertIn("exit 0", bundle[phase_exit:bundle.index('swift build', phase_exit)])
        def ancestors(name):
            needs = jobs[name].get("needs", [])
            if isinstance(needs, str): needs = [needs]
            return set(needs).union(*(ancestors(parent) for parent in needs))
        self.assertEqual({name for name in jobs if "release" in ancestors(name)}, {
            "candidate-seal", "sealed-image", "diagnostic-acceptance", "bpy-runtime", "external-user-acceptance", "chat-hang-replay",
            "musicvideo-analysis-acceptance", "private-audio-pending", "acceptance-pending", "publish", "ci-time-budget",
        })
        for name, job in jobs.items():
            if "release" not in ancestors(name):
                continue
            direct = job["needs"] if isinstance(job["needs"], list) else [job["needs"]]
            for artifact_only in (True, False):
                for deferred in ((False, True) if artifact_only else (False,)):
                    if name in ('acceptance-pending', 'ci-time-budget'):expected = False
                    elif name == 'private-audio-pending':expected = artifact_only and deferred
                    elif name == 'musicvideo-analysis-acceptance':expected = artifact_only and not deferred
                    elif name == 'chat-hang-replay':expected = artifact_only
                    elif name == 'publish':expected = not artifact_only
                    elif name == 'candidate-seal':expected = True
                    elif name == 'sealed-image':expected = artifact_only
                    else:
                        self.assertIn(name, ('diagnostic-acceptance', 'bpy-runtime', 'external-user-acceptance'))
                        expected = True
                    with self.subTest(job=name, artifact_only=artifact_only, deferred=deferred):
                        self.assertEqual(condition_enabled(job.get('if'), artifact_only, artifact_only,
                            ancestry_success=False, defer_private_audio=deferred), expected)
                        if expected:
                            for failed in direct:
                                remains_pending = name == 'private-audio-pending' and failed in ('release', 'candidate-seal')
                                self.assertEqual(condition_enabled(job.get('if'), artifact_only, artifact_only,
                                    ancestry_success=False, needs_results={failed: 'failure'},
                                    defer_private_audio=deferred), remains_pending, (name, failed, deferred))

    def test_notary_journal_binds_payload_and_submission(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tool = root / "notarytool"
            tool.write_text('#!/bin/bash\nprintf "%s\\n" "$1" >> "$CALLS"\n'
                            f'if [ "$1" = submit ]; then echo \'{{"id":"{UUID}"}}\'; '
                            f'elif [ "$1" = info ]; then echo \'{{"id":"{UUID}","status":"Accepted"}}\'; fi\n')
            tool.chmod(0o755)
            artifact = root / "artifact.zip"
            artifact.write_bytes(b"signed-input")
            calls = root / "calls"
            state = root / "notary"
            environment = dict(os.environ, NOTARYTOOL_BIN=str(tool), NOTARY_KEY_FILE="fake.p8", NOTARY_KEY_ID="key",
                               NOTARY_ISSUER="issuer", NOTARY_STATE_DIR=str(state), NOTARY_RETRY_DELAY_SECONDS="0",
                               CALLS=str(calls), GITHUB_SHA=SOURCE)
            def execute():
                return subprocess.run(["bash", str(ROOT / "scripts/notarize.sh"), str(artifact)], env=environment,
                                      stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
            self.assertEqual(execute().returncode, 0)
            self.assertEqual(execute().returncode, 0)
            self.assertEqual(calls.read_text().splitlines(), ["submit", "info", "info"])
            journal = state / (checkpoint.checksum(artifact) + ".json")
            receipt = json.loads(journal.read_text())
            self.assertEqual(receipt["submissionID"], UUID)
            for key, value in (("sha256", "0" * 64), ("sourceSHA", "b" * 40), ("submissionID", "invalid")):
                checkpoint.write(journal, dict(receipt, **{key: value}))
                with self.subTest(key=key): self.assertNotEqual(execute().returncode, 0)
            checkpoint.write(journal, receipt)
            artifact.write_bytes(b"new-payload")
            self.assertEqual(execute().returncode, 0)
            self.assertEqual(calls.read_text().splitlines(), ["submit", "info", "info", "submit", "info"])
            base = root / "chain"
            base.mkdir()
            manifest, _ = self.signed(base)
            shutil.copytree(base / "original/NexGenVideo.app", base / ".build/NexGenVideo.app")
            dmg = base / "original/NexGenVideo.dmg"
            dmg.write_bytes(b"same-signed-dmg-before-Apple-wait")
            old_context = {"schema": "release-notary-context/v1", "repository": checkpoint.REPOSITORY,
                           "sourceSHA": SOURCE, "buildRunID": 123, "runID": 321}
            current = dict(old_context, runID=456)
            state = base / "notary"
            state.mkdir()
            checkpoint.write(state / "context.json", current)
            responses, sources, job = self.notary_run(base / "first", 321, old_context,
                manifest["appTreeSHA256"], dmg, base / "original/plugins.tar.gz")
            state_artifact = responses["actions/artifacts/3210"]
            state_artifact["name"] = "release-dmg-notary-submission-" + SOURCE
            def fake_mac(*args):
                if args[:2] == ("hdiutil", "attach"):
                    shutil.copytree(base / "original/NexGenVideo.app", Path(args[-1]) / "NexGenVideo.app")
                elif args[:2] == ("hdiutil", "detach"):
                    return
                elif args[0] == "ditto":
                    shutil.copytree(args[1], args[2], dirs_exist_ok=True)
                else:
                    self.assertEqual(args[0], "tar")
                    subprocess.run(args, check=True, stdin=subprocess.DEVNULL, timeout=10)
            environment = dict(GITHUB_SHA=SOURCE, NOTARY_STATE_DIR=str(state), GITHUB_OUTPUT=str(base / "output"))
            with chdir(base), patch.dict(os.environ, environment), patch.object(checkpoint, "api", side_effect=responses.__getitem__), \
                    patch.object(checkpoint, "download", side_effect=lambda item, destination: shutil.copyfile(sources[item["id"]], destination)), \
                    patch.object(checkpoint, "run", side_effect=fake_mac):
                binding = base / "first-binding"
                checkpoint.prepare_notary(321, binding)
                checkpoint.restore_notary(binding)
                self.assertEqual((base / ".build/NexGenVideo.dmg").read_bytes(), dmg.read_bytes())
                self.assertIn("dmg_present=true\n", (base / "output").read_text())
                next_checkpoint = base / "next-dmg"
                checkpoint.create_dmg(next_checkpoint)
                next_manifest = json.loads((next_checkpoint / "dmg-checkpoint.json").read_text())
                self.assertEqual(next_manifest["context"], current)
                self.assertEqual((next_checkpoint / "NexGenVideo.dmg").read_bytes(), dmg.read_bytes())
                second_responses, second_sources, second_job = self.notary_run(base / "second", 456, current,
                    manifest["appTreeSHA256"], next_checkpoint / "NexGenVideo.dmg", next_checkpoint / "plugins.tar.gz", restored=True)
                responses.update(second_responses)
                sources.update(second_sources)
                checkpoint.prepare_notary(456, base / "second-binding")
                second_job["steps"][1]["conclusion"] = "failure"
                with self.assertRaises(ValueError): checkpoint.prepare_notary(456, base / "bad-restore")
                (binding / "state.zip").write_bytes(b"tampered-state")
                with self.assertRaises(ValueError): checkpoint.restore_notary(binding)

    def test_notary_checkpoint_selection_preserves_final_state_and_rejects_ambiguity(self):
        final, dmg, app = ({"id": number, "name": prefix + SOURCE} for number, prefix in enumerate((
            "release-notary-state-", "release-dmg-notary-submission-", "release-app-notary-submission-"), 1))
        self.assertIs(checkpoint.notary_state_entry([app], SOURCE), app)
        self.assertIs(checkpoint.notary_state_entry([app, dmg], SOURCE), dmg)
        self.assertIs(checkpoint.notary_state_entry([app, final, dmg], SOURCE), final)
        self.assertIsNone(checkpoint.notary_state_entry([{"name": "release-notary-state-" + "f" * 40}], SOURCE))
        for duplicate in (final, dmg, app):
            with self.subTest(duplicate=duplicate["name"]), self.assertRaises(ValueError):
                checkpoint.notary_state_entry([final, dmg, app, dict(duplicate)], SOURCE)

    def test_missing_remote_submission_checkpoint_cannot_authorize_another_upload(self):
        for name in ("Submit App notarization exactly once", "Submit DMG notarization exactly once",
                     "Notarize and staple app", "Notarize and staple DMG",
                     "Notarize and staple downloadable format packs"):
            job = {"name": "release", "steps": [{"name": name, "conclusion": "cancelled"}]}
            with self.subTest(name=name), patch.dict(os.environ, GITHUB_RUN_ID="999"):
                with self.assertRaisesRegex(ValueError, "outcome is unknown"):
                    checkpoint.require_saved_notary({"id": 123, "head_sha": SOURCE}, [job], [], Path("unused"))
            for result in ("skipped", None):
                job["steps"][0]["conclusion"] = result
                checkpoint.require_notary_checkpoint([], SOURCE, job)
            job["steps"][0]["conclusion"] = "success"
            checkpoint.require_notary_checkpoint([{"name": "release-notary-state-" + SOURCE}], SOURCE, job)
        job = {"steps": [{"name": "Submit DMG notarization exactly once", "status": "in_progress"}]}
        with self.assertRaisesRegex(ValueError, "outcome is unknown"):
            checkpoint.require_notary_checkpoint([{"name": "release-app-notary-submission-" + SOURCE}], SOURCE, job)

    def test_each_entered_apple_phase_requires_its_own_intent_bound_payload_identity(self):
        producer = {"id": 123, "head_sha": SOURCE}
        job = {"run_attempt": 1, "steps": [{"name": "Submit App notarization exactly once", "conclusion": "success"},
                                          {"name": "Submit DMG notarization exactly once", "conclusion": "cancelled"}]}
        intents = {role: {"schema": "release-notary-intent/v1", "repository": "iret77/nexgenvideo",
            "sourceSHA": SOURCE, "producerSourceSHA": SOURCE, "runID": "123", "attempt": "1", "role": role,
            "sha256": digit * 64, "existingSubmissionID": ""} for role, digit in (("app", "a"), ("dmg", "d"))}
        inventory = [{"name": "release-" + role + "-notary-intent-" + SOURCE, "role": role} for role in intents]
        journals = {value["sha256"]: {"sha256": value["sha256"], "sourceSHA": SOURCE, "submissionID": UUID}
                    for value in intents.values()}
        def verify():
            checkpoint.require_notary_payload_coverage(inventory, SOURCE, producer, job, journals,
                lambda item, name: intents[item["role"]])
        verify()
        dmg_sha = intents["dmg"]["sha256"]
        original = journals.pop(dmg_sha)
        with self.assertRaisesRegex(ValueError, "outcome is unknown"): verify()
        journals[dmg_sha] = original
        for key, bad in (("sha256", "f" * 64), ("producerSourceSHA", "b" * 40), ("role", "app"),
                         ("runID", "124"), ("existingSubmissionID", "87654321-1234-1234-1234-123456789abc")):
            before = intents["dmg"][key]; intents["dmg"][key] = bad
            with self.subTest(key=key), self.assertRaises(ValueError): verify()
            intents["dmg"][key] = before
        inventory.pop()
        with self.assertRaisesRegex(ValueError, "intent is missing"): verify()

    def embedded(self, manifest):
        return dict(manifest, nativeEvidence={"schema": "fresh-release-tests/v1", "suite": {"sourceSHA": SOURCE}})

    def test_sealed_manifest_binds_its_own_run_and_notarization_mode(self):
        with tempfile.TemporaryDirectory() as directory:
            manifest, _ = self.signed(Path(directory))
            for mode in checkpoint.NOTARY_MODES:
                checkpoint.verify_manifest(dict(manifest, notaryMode=mode), SOURCE, 123, 1)
            broken = {"other-run": dict(manifest, nativeEvidence=dict(manifest["nativeEvidence"], runID=124)),
                      "other-source": dict(manifest, nativeEvidence=dict(manifest["nativeEvidence"], sourceSHA="b" * 40)),
                      "extra-evidence": dict(manifest, nativeEvidence=dict(manifest["nativeEvidence"], suite={})),
                      "no-mode": {key: value for key, value in manifest.items() if key != "notaryMode"},
                      "unknown-mode": dict(manifest, notaryMode="app-only"),
                      "embedded-tests": self.embedded(manifest)}
            for name, value in broken.items():
                with self.subTest(name), self.assertRaises(ValueError):
                    checkpoint.verify_manifest(value, SOURCE, 123, 1)

    def test_continuation_accepts_a_parallel_signer_only_with_its_recorded_steps_and_sealed_tests(self):
        with tempfile.TemporaryDirectory() as directory, self.passed_tests():
            root = Path(directory)
            manifest, archive = self.signed(root)
            run = {"id": 123, "head_sha": SOURCE, "repository": {"full_name": checkpoint.REPOSITORY},
                   "path": ".github/workflows/release.yml", "event": "workflow_dispatch", "run_attempt": 1,
                   "actor": {"login": "iret77"}, "status": "completed"}
            tests = {"name": "release-tests", "head_sha": SOURCE, "run_attempt": 1, "conclusion": "success", "labels": ["macrunner"]}
            for name, value, jobs, accepted in (
                    ("recorded", manifest, [tests, self.signer()], True),
                    ("unrecorded", manifest, [tests, self.signer(checkpoint.SIGNING_STEPS[:2])], False),
                    ("embedded-tests", self.embedded(manifest), [tests, self.signer()], False),
                    ("no-signer", manifest, [tests], False)):
                with self.subTest(name):
                    proof = root / (name + "-proof.zip")
                    with zipfile.ZipFile(proof, "w") as zipped:
                        zipped.writestr("manifest.json", json.dumps(value))
                    prefix = "release-signed-input-" + SOURCE
                    payload_item, proof_item = self.artifact(run, prefix, archive, 100), self.artifact(run, prefix + "-proof", proof, 101)
                    responses = {"actions/runs/123": run, "actions/runs/123/attempts/1/jobs?per_page=100": {"total_count": len(jobs), "jobs": jobs},
                        "actions/runs/123/artifacts?per_page=100": {"total_count": 2, "artifacts": [payload_item, proof_item]},
                        "actions/artifacts/100": payload_item, "actions/artifacts/101": proof_item}
                    with patch.dict(os.environ, GITHUB_SHA=SOURCE, GITHUB_REPOSITORY=checkpoint.REPOSITORY, GITHUB_RUN_ID="456"), \
                            patch.object(checkpoint, "api", side_effect=responses.__getitem__), \
                            patch.object(checkpoint, "download", side_effect=lambda item, destination: shutil.copyfile(proof, destination)):
                        if accepted:
                            checkpoint.prepare(123, root / name)
                            binding = json.loads((root / name / "binding.json").read_text())
                            self.assertEqual(binding["builder"]["name"], "release")
                        else:
                            with self.assertRaises(ValueError): checkpoint.prepare(123, root / name)

    def parallel_build(self, root):
        app = root / ".build/NexGenVideo.app"
        (app / "Contents/MacOS").mkdir(parents=True)
        (app / "Contents/MacOS/NexGenVideo").write_bytes(b"parallel signed app")
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": APP_VERSION,
            "CFBundleVersion": "142", "NGVSourceCommit": SOURCE, "NGVPluginCatalogURL": "https://example.test/catalog.json"}))
        (root / ".build/bpy-source").mkdir()
        (root / ".build/bpy-source/bpy-source-receipt.json").write_text('{"qualified":true}\n')
        event = root / "event.json"
        event.write_text(json.dumps({"inputs": {"version": APP_VERSION, "internal_image_only": True}}))
        def tools(*args):
            if args[0] == "/usr/bin/ditto":
                with zipfile.ZipFile(args[-1], "w") as archive:
                    for path in sorted(app.rglob("*")):
                        archive.write(path, path.relative_to(app.parent).as_posix())
            elif args[0] == "tar":
                Path(args[2]).write_bytes(b"archive " + args[-1].encode())
            else:
                self.assertIn(args[0], ("codesign", "dsymutil"))
        environment = dict(GITHUB_REPOSITORY=checkpoint.REPOSITORY, GITHUB_SHA=SOURCE, GITHUB_RUN_ID="777",
            GITHUB_RUN_ATTEMPT="1", GITHUB_JOB="release", GITHUB_EVENT_PATH=str(event), REL_VERSION=APP_VERSION,
            BUILD_NUMBER="142", PLUGIN_CATALOG_URL="https://example.test/catalog.json", NGV_NOTARY_MODE="dmg-only",
            GITHUB_ENV=str(root / "env"), NOTARY_STATE_DIR=str(root / "notary"))
        return app, event, tools, environment

    def test_parallel_signed_record_names_sealed_tests_and_is_adopted_in_place(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app, event, tools, environment = self.parallel_build(root)
            with chdir(root), patch.dict(os.environ, environment), patch.object(checkpoint, "run", side_effect=tools), \
                    patch.object(checkpoint.subprocess, "check_output", return_value=str(root / "bin") + "\n"):
                checkpoint.create(root / "signed")
                manifest = json.loads((root / "signed/manifest.json").read_text())
                self.assertEqual(manifest["nativeEvidence"], {"schema": checkpoint.SEALED_TESTS, "sourceSHA": SOURCE, "runID": 777})
                self.assertEqual(manifest["notaryMode"], "dmg-only")
                checkpoint.adopt(root / "signed")
            self.assertEqual((root / ".build/NexGenVideo.zip").read_bytes(), (root / "signed/NexGenVideo.zip").read_bytes())
            self.assertIn("NGV_SIGNED_APP_ARCHIVE_SHA256=" + manifest["files"]["NexGenVideo.zip"]["sha256"], (root / "env").read_text())
            self.assertEqual(json.loads((root / "notary/context.json").read_text()),
                {"schema": "release-notary-context/v1", "repository": checkpoint.REPOSITORY,
                 "sourceSHA": SOURCE, "buildRunID": 777, "runID": 777})
            for name, change in (("build", {"BUILD_NUMBER": "143"}), ("mode", {"NGV_NOTARY_MODE": "app-and-dmg"}),
                                 ("job", {"GITHUB_JOB": "release-tests"})):
                with self.subTest(name), chdir(root), patch.dict(os.environ, dict(environment, **change)), \
                        patch.object(checkpoint, "run", side_effect=tools), self.assertRaises(ValueError):
                    checkpoint.adopt(root / "signed")
            (app / "Contents/MacOS/NexGenVideo").write_bytes(b"changed after record")
            with chdir(root), patch.dict(os.environ, environment), patch.object(checkpoint, "run", side_effect=tools), \
                    self.assertRaisesRegex(ValueError, "differs from its record"):
                checkpoint.adopt(root / "signed")

    def test_sealed_tests_are_exclusive_to_a_fresh_parallel_release_job(self):
        for name, change, inputs in (("continuation", {}, {"signed_build_run_id": "1"}),
                                     ("other-job", {"GITHUB_JOB": "release-tests"}, {}),
                                     ("no-mode", {"NGV_NOTARY_MODE": ""}, {})):
            with self.subTest(name), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                app, event, tools, environment = self.parallel_build(root)
                event.write_text(json.dumps({"inputs": {"version": APP_VERSION, **inputs}}))
                with chdir(root), patch.dict(os.environ, dict(environment, **change)), \
                        patch.object(checkpoint, "run", side_effect=tools), \
                        patch.object(checkpoint.subprocess, "check_output", return_value=str(root / "bin") + "\n"), \
                        self.assertRaisesRegex(ValueError, "sealed Release tests"):
                    checkpoint.create(root / "signed")

    def test_internal_image_binds_the_candidate_seal_and_mounted_notarization(self):
        from candidate_seal import SCHEMA, canonical
        from notarization_proof import summary
        from test_notarization_proof import sample_proof
        run = {'id': 12, 'run_attempt': 1, 'actor': {'login': 'iret77'},
               'head_branch': 'iret77/rc-delivery-base-795', 'head_sha': SOURCE}
        suite = {'sourceSHA': SOURCE, 'completed': True, 'configuration': 'release', 'scope': 'all', 'filter': ''}
        manifest = {'identity': {'build': '141', 'version': '1.8.0'}, 'notaryMode': 'dmg-only',
                    'nativeEvidence': {'schema': checkpoint.SEALED_TESTS, 'sourceSHA': SOURCE, 'runID': 12}}
        seal = {'schema': SCHEMA, 'harnessSourceSHA': SOURCE, 'sourceSHA': SOURCE, 'runID': 12, 'attempt': 1,
                'signedManifestSHA256': canonical(manifest), 'signedManifestRunID': 12, 'dmgSHA256': 'a' * 64, 'notaryMode': 'dmg-only',
                'identity': {'build': '141', 'version': '1.8.0'}, 'product': {'notaryMode': 'dmg-only'},
                'tests': {'schema': 'fresh-release-tests/v1', 'suite': suite, 'origin': {'runID': 12}}}
        app = {'NGVSourceCommit': SOURCE, 'CFBundleVersion': '141', 'CFBundleShortVersionString': '1.8.0',
               'treeSHA256': 'a' * 64}
        mounted = dict.fromkeys(('dmgSHA256', 'mountedAppTreeSHA256', 'mountedPackTreeSHA256', 'packTreeSHA256',
                                 'archiveSHA256', 'runtimeInputSHA256', 'bpySourceReceiptSHA256',
                                 'diagnosticAppTreeSHA256'), 'a' * 64)
        mounted.update(schema='nexgenvideo/release-workspace-producer/1', app=app, packOrigin='mounted-dmg',
                       sourceSHA=SOURCE, runID='12', runAttempt='1', notarization=summary(sample_proof('a' * 64)))
        variants = ('valid', 'seal-on-macrunner', 'embedded-tests', 'tests-from-other-run', 'other-dmg',
                    'other-mode', 'no-diagnostic-tree', 'no-notarization', 'full-proof', 'other-manifest', 'failed-seal',
                    'foreign-builder', 'restored-build', 'unrecorded-build', 'one-signing-step-missing', 'build-of-another-run', 'wrong-attempt', 'different-pack', 'wrong-digest')
        for variant in variants:
            seal_record, mounted_record = copy.deepcopy(seal), copy.deepcopy(mounted)
            if variant == 'embedded-tests': seal_record['tests'] = {'schema': 'fresh-release-tests/v1', 'embedded': True}
            if variant == 'build-of-another-run': seal_record['signedManifestRunID'] = seal_record['tests']['origin']['runID'] = 11
            if variant == 'tests-from-other-run': seal_record['tests']['origin']['runID'] = 11
            if variant == 'other-dmg': seal_record['dmgSHA256'] = 'c' * 64
            if variant == 'other-mode': mounted_record['notarization']['mode'] = 'app-and-dmg'
            if variant == 'no-diagnostic-tree': mounted_record.pop('diagnosticAppTreeSHA256')
            if variant == 'no-notarization': mounted_record.pop('notarization')
            if variant == 'different-pack': mounted_record['mountedPackTreeSHA256'] = 'b' * 64
            if variant == 'full-proof': mounted_record['notarization'] = sample_proof('a' * 64)
            signed = dict(manifest, identity={'build': '140', 'version': '1.8.0'}) if variant == 'other-manifest' else manifest
            jobs, artifacts, data = [], [], {}
            for number, (role, labels, name, member, value) in enumerate((
                    ('candidate-seal', ['macrunner'] if variant == 'seal-on-macrunner' else ['ubuntu-24.04'],
                     'release-candidate-seal', 'release-candidate-seal.json', seal_record),
                    ('release', ['macrunner'], 'release-workspace-producer', 'release-workspace-producer.json', mounted_record),
                    ('release', ['macrunner'], 'release-signed-input-' + SOURCE + '-proof', 'manifest.json', signed)),
                    start=1):
                if number != 3:
                    jobs.append(dict(id=number, name=role, labels=labels,
                                     conclusion='failure' if variant == 'failed-seal' and number == 1 else 'success',
                                     status='completed', run_attempt=1, run_id=12, head_sha=SOURCE,
                                     steps=[{'name': name, 'conclusion': 'success'} for name in
                                            (() if variant == 'unrecorded-build' else checkpoint.SIGNING_STEPS[1:]
                                             if variant == 'one-signing-step-missing' else checkpoint.SIGNING_STEPS)
                                            + ((checkpoint.RESTORE_STEP,) if variant == 'restored-build' else ())],
                                     started_at='2025-01-01T00:00:00Z', completed_at='2025-01-01T00:05:00Z'))
                archive = io.BytesIO()
                with zipfile.ZipFile(archive, 'w') as bundle:
                    bundle.writestr(member, json.dumps(value))
                data[number] = archive.getvalue()
                artifacts.append(dict(id=number, name=name, size_in_bytes=len(data[number]), expired=False,
                    workflow_run={'id': 12, 'head_sha': SOURCE}, digest='sha256:' + hashlib.sha256(data[number]).hexdigest(),
                    created_at='2025-01-01T00:01:00Z', updated_at='2025-01-01T00:02:00Z', expires_at='2099-01-01T00:00:00Z'))
            if variant == 'foreign-builder': jobs[1]['head_sha'] = 'b' * 40
            if variant == 'wrong-attempt': jobs[1]['run_attempt'] = 2
            if variant == 'wrong-digest': artifacts[1]['digest'] = 'sha256:' + 'f' * 64
            with self.subTest(variant=variant), tempfile.TemporaryDirectory() as temp, \
                    patch.dict(os.environ, RUNNER_TEMP=temp, GITHUB_SHA=SOURCE), \
                    patch.object(checkpoint.subprocess, 'check_output', side_effect=[SOURCE, b'']), \
                    patch.object(checkpoint, 'api', return_value={'total_count': 3, 'artifacts': artifacts}), \
                    patch.object(checkpoint, 'verify_manifest', side_effect=lambda value, source, run_id, attempt: value), \
                    patch.object(checkpoint, 'download', side_effect=lambda item, path: path.write_bytes(data[item['id']])):
                if variant == 'valid':
                    result = checkpoint.internal_image_evidence(run, {'jobs': jobs}, SOURCE)
                    self.assertEqual(result['diagnosticAppTreeSHA256'], 'a' * 64)
                    self.assertEqual(sorted(result['evidenceArtifacts']), ['release-candidate-seal',
                                     'release-signed-input-' + SOURCE + '-proof', 'release-workspace-producer'])
                else:
                    with self.assertRaises(ValueError):
                        checkpoint.internal_image_evidence(run, {'jobs': jobs}, SOURCE)

    @contextlib.contextmanager
    def passed_tests(self):
        """The Release tests of the signing run count as passed; the continuation tests check them for real."""
        with patch.object(candidate_seal, "release_run", return_value=({}, [])), \
                patch.object(candidate_seal, "signed_tests") as tests:
            yield tests

    def continued_image(self, root, selector, retained=False, before_continuing=lambda jobs, listed: None):
        """Run 123 signs and tests, run 456 continues it with `selector` and is sealed by the real seal."""
        import internal_release_tests
        from notarization_proof import summary
        from test_notarization_proof import sample_proof
        branch, digest = 'iret77/rc-delivery-base-795', 'd' * 64
        manifest, payload = self.signed(root)
        responses, payloads, listed = {}, {}, {}

        def add_run(run_id, jobs):
            run = {'id': run_id, 'head_sha': SOURCE, 'repository': {'full_name': checkpoint.REPOSITORY},
                   'path': '.github/workflows/release.yml', 'event': 'workflow_dispatch', 'run_attempt': 1,
                   'actor': {'login': 'iret77'}, 'status': 'completed', 'conclusion': 'failure', 'head_branch': branch}
            responses[f'actions/runs/{run_id}'] = run
            responses[f'actions/runs/{run_id}/attempts/1/jobs?per_page=100'] = {'total_count': len(jobs), 'jobs': jobs}
            listed[run_id] = []
            return run

        def add_artifact(run_id, identifier, name, members=None, path=None):
            if path is None:
                path = root / f'{identifier}.zip'
                with zipfile.ZipFile(path, 'w') as archive:
                    for member, value in members.items():
                        archive.writestr(member, json.dumps(value))
            item = self.artifact(responses[f'actions/runs/{run_id}'], name, path, identifier)
            payloads[identifier], responses[f'actions/artifacts/{identifier}'] = path, item
            listed[run_id].append(item)

        def api(path):
            if path in responses:
                return copy.deepcopy(responses[path])
            run_id, name = int(path.split('/')[2]), path.partition('?name=')[2].partition('&')[0]
            found = [item for item in listed[run_id] if not name or item['name'] == name]
            return copy.deepcopy({'total_count': len(found), 'artifacts': found})

        def job(identifier, name, run_id, labels=('macrunner',), steps=()):
            return dict(self.signer(steps), id=identifier, name=name, run_id=run_id, labels=list(labels), conclusion='success')

        original = [job(3, 'release-tests', 123, steps=(candidate_seal.TEST_STEP,)),
                    dict(job(5, 'release', 123, steps=checkpoint.SIGNING_STEPS), conclusion='failure')]
        add_run(123, original)
        prefix = 'release-signed-input-' + SOURCE
        add_artifact(123, 100, prefix, path=payload)
        add_artifact(123, 101, prefix + '-proof', {'manifest.json': manifest})
        suite = {'sourceSHA': SOURCE, 'completed': True, 'configuration': 'release', 'scope': 'all', 'filter': '', 'phases': []}
        if retained:
            # The signing run took its tests from run 90 and bound them at its gate.
            original[0] = dict(job(3, 'release-tests', 123), conclusion='skipped')
            original.append(job(8, 'release-gate', 123, steps=('Bind exact PR source checks',
                'Verify the original internal Release test run against the merged PR', 'Retain the verified internal Release test binding')))
            responses['actions/runs/123/attempts/1/jobs?per_page=100'] = {'total_count': len(original), 'jobs': original}
            for step in original[-1]['steps']: step['status'] = 'completed'
            counts = {'xctest': 2, 'swiftTesting': 2}
            tested = dict(suite, sourceSHA='c' * 40, serialAppTests=True, testExecutions=8,
                          phases=[{'name': name, 'status': 'verified-execution'} for name in internal_release_tests.PHASES],
                          combinedFrameworks={'passed': True, 'failures': [], 'startedRuns': counts, 'completedRuns': counts})
            origin = {'artifactID': 9, 'jobID': 10, 'runID': 90, 'sha256': '9' * 64}
            add_artifact(123, 102, internal_release_tests.PROOF, {'internal-tests.json': {
                'schema': internal_release_tests.SCHEMA, 'sourceSHA': SOURCE, 'runID': 123, 'origin': origin, 'inputOrigin': origin,
                'suite': tested, 'inputs': {'schema': 'internal-test-inputs/v1', 'prRunID': 80, 'runID': 90, 'attempt': 1,
                    'sourceSHA': 'c' * 40, 'checkoutSHA': 'b' * 40, 'treeSHA': 'e' * 40, 'toolchain': {'sdk': 'current'},
                    'version': manifest['identity']['version'], 'build': manifest['identity']['build']}}})
        else:
            add_artifact(123, 102, 'release-tests-result', {'suite.json': suite})
        before_continuing(original, listed[123])
        environment = dict(GITHUB_SHA=SOURCE, GITHUB_REPOSITORY=checkpoint.REPOSITORY, GITHUB_RUN_ID='456', GITHUB_RUN_ATTEMPT='1',
                           GITHUB_JOB='candidate-seal', RUNNER_TEMP=str(root), GITHUB_OUTPUT=str(root / 'output'), INTERNAL_TEST_RUN='')
        github = lambda: (patch.dict(os.environ, environment), patch.object(checkpoint, 'api', side_effect=api),
                          patch.object(internal_release_tests, 'git', return_value='e' * 40),
                          patch.object(candidate_seal, 'api', side_effect=api), *(patch.object(module, 'download',
                          side_effect=lambda item, path: shutil.copyfile(payloads[item['id']], path)) for module in (checkpoint, candidate_seal)))
        with contextlib.ExitStack() as stack:
            for item in github(): stack.enter_context(item)
            build_run = 123
            if selector == 'notary_progress_run_id':
                dmg = root / 'original/NexGenVideo.dmg'
                dmg.write_bytes(b'dmg-of-a-continuation-that-failed-at-Apple')
                context = {'schema': 'release-notary-context/v1', 'repository': checkpoint.REPOSITORY, 'sourceSHA': SOURCE,
                           'buildRunID': 123, 'runID': 321}
                notary, files, _ = self.notary_run(root / 'notary', 321, context, manifest['appTreeSHA256'], dmg,
                                                   root / 'original/plugins.tar.gz')
                responses.update(notary); payloads.update(files)
                checkpoint.prepare_notary(321, root / 'notary-binding')
                build_run = int(re.search('^build_run_id=([0-9]+)$', (root / 'output').read_text(), re.M).group(1))
            checkpoint.prepare(build_run, root / 'binding')
            restored = json.loads((root / 'binding/binding.json').read_text())['manifest']
            proof, info = sample_proof(digest), restored['identity']
            app = {'NGVSourceCommit': SOURCE, 'CFBundleVersion': info['build'], 'CFBundleShortVersionString': info['version'],
                   'treeSHA256': 'e' * 64}
            producer = dict.fromkeys(('mountedAppTreeSHA256', 'mountedPackTreeSHA256', 'packTreeSHA256', 'archiveSHA256',
                                      'runtimeInputSHA256', 'bpySourceReceiptSHA256', 'diagnosticAppTreeSHA256'), 'e' * 64)
            producer.update(schema='nexgenvideo/release-workspace-producer/1', app=app, packOrigin='mounted-dmg', dmgSHA256=digest,
                            sourceSHA=SOURCE, runID='456', runAttempt='1', notarization=summary(proof))
            image = {'schema': 'nexgenvideo/release-image-check/1', 'passed': True, 'dmgSHA256': digest,
                     'expected': {'build': info['build'], 'version': info['version'], 'sourceSHA': SOURCE, 'notaryMode': 'dmg-only'}}
            jobs = [job(6, 'release', 456, steps=(checkpoint.RESTORE_STEP,)), job(7, 'candidate-seal', 456, labels=('ubuntu-24.04',))]
            run = add_run(456, jobs)
            add_artifact(456, 200, 'release-candidate-binding', {'manifest.json': restored, 'release-image-check.json': image,
                         'release-workspace-producer.json': producer, 'notarization-proof.json': proof})
            add_artifact(456, 201, 'release-workspace-producer', {'release-workspace-producer.json': producer})
            sealed = candidate_seal.seal(root / 'seal')

        def bind(change=lambda seal, responses, manifest: None):
            seal, signed_manifest = copy.deepcopy(sealed), copy.deepcopy(manifest)
            kept = copy.deepcopy(responses), copy.deepcopy(listed)
            try:
                change(seal, responses, signed_manifest)
                add_artifact(456, 202, 'release-candidate-seal', {'release-candidate-seal.json': seal})
                if signed_manifest != manifest:
                    listed[123] = [item for item in listed[123] if item['id'] != 101]
                    add_artifact(123, 103, prefix + '-proof', {'manifest.json': signed_manifest})
                with contextlib.ExitStack() as stack:
                    for item in github(): stack.enter_context(item)
                    stack.enter_context(patch.object(checkpoint.subprocess, 'check_output', side_effect=[SOURCE, b'']))
                    return checkpoint.internal_image_evidence(run, {'jobs': jobs}, SOURCE)
            finally:
                for current, original in zip((responses, listed), kept):
                    current.clear(); current.update(original)
        return bind, sealed, jobs

    def test_continued_internal_image_binds_to_the_run_that_signed_and_tested_it(self):
        for selector in checkpoint.CONTINUATION_INPUTS:
            with self.subTest(selector=selector), tempfile.TemporaryDirectory() as directory:
                bind, sealed, _ = self.continued_image(Path(directory), selector)
                self.assertEqual((sealed['runID'], sealed['signedManifestRunID'], sealed['tests']['origin']['runID']), (456, 123, 123))
                image = bind()
                self.assertEqual((image['runID'], image['dmgSHA256']), ('456', 'd' * 64))
                self.assertEqual({name: (item['runID'], item['jobID']) for name, item in image['evidenceArtifacts'].items()},
                                 {'release-candidate-seal': (456, 7), 'release-workspace-producer': (456, 6),
                                  'release-signed-input-' + SOURCE + '-proof': (123, 5)})

    def test_continuation_is_refused_before_packaging_when_its_build_has_no_passed_tests(self):
        def failed(jobs, listed): jobs[0]['conclusion'] = 'failure'
        def no_result(jobs, listed): listed.pop()
        def failed_gate(jobs, listed): jobs[2]['conclusion'] = 'failure'
        for selector in checkpoint.CONTINUATION_INPUTS:
            for retained, change in ((False, failed), (False, no_result), (True, failed_gate), (True, no_result)):
                with self.subTest(selector=selector, change=change.__name__, retained=retained), \
                        tempfile.TemporaryDirectory() as directory:
                    root = Path(directory)
                    with self.assertRaises(ValueError):
                        self.continued_image(root, selector, retained=retained, before_continuing=change)
                    self.assertTrue((root / 'binding/proof.zip').exists())
                    self.assertFalse((root / 'binding/binding.json').exists())
                    self.assertFalse((root / 'seal').exists())

    def test_gate_checks_the_build_behind_a_saved_notarization_too(self):
        steps = yaml.safe_load((ROOT / '.github/workflows/release.yml').read_text())['jobs']['release-gate']['steps']
        names = [step.get('name') for step in steps]
        build = names.index('Validate prior signed build and its Release tests')
        self.assertLess(names.index('Validate prior notarization'), build)
        self.assertEqual(steps[build]['if'], "inputs.signed_build_run_id != '' || inputs.notary_progress_run_id != ''")
        self.assertEqual(steps[build]['env']['SIGNED_BUILD_RUN'],
                         '${{ steps.prior-notary.outputs.build_run_id || inputs.signed_build_run_id }}')

    def test_continued_internal_image_keeps_the_retained_tests_its_signing_run_bound(self):
        jobs = lambda responses: responses['actions/runs/123/attempts/1/jobs?per_page=100']['jobs']
        for selector in checkpoint.CONTINUATION_INPUTS:
            with self.subTest(selector=selector), tempfile.TemporaryDirectory() as directory:
                bind, sealed, _ = self.continued_image(Path(directory), selector, retained=True)
                self.assertEqual((sealed['runID'], sealed['signedManifestRunID'], sealed['tests']['runID'],
                                  sealed['tests']['inputs']['runID']), (456, 123, 123, 90))
                self.assertEqual(bind()['dmgSHA256'], 'd' * 64)
                for name, change, reason in (
                        ('binding-of-the-image-run', lambda seal, responses, manifest: seal['tests'].update(runID=456), 'differ from the sealed'),
                        ('binding-of-another-job', lambda seal, responses, manifest: seal['tests']['binding'].update(jobID=99), 'binding differs'),
                        ('tests-ran-there-after-all', lambda seal, responses, manifest: jobs(responses)[0].update(conclusion='success'), 'skipped job'),
                        ('failed-gate', lambda seal, responses, manifest: jobs(responses)[2].update(conclusion='failure'), 'job identity'),
                        ('gate-without-binding', lambda seal, responses, manifest: jobs(responses)[2]['steps'].pop(), 'Missing successful step')):
                    with self.subTest(name), self.assertRaisesRegex(ValueError, reason):
                        bind(change)

    def test_continued_internal_image_rejects_every_foreign_or_failed_original(self):
        original_jobs = lambda responses: responses['actions/runs/123/attempts/1/jobs?per_page=100']['jobs']
        def seal_change(path, value):
            def change(seal, responses, manifest):
                target = seal
                for key in path[:-1]: target = target[key]
                target[path[-1]] = value
            return change
        def run_change(**fields): return lambda seal, responses, manifest: responses['actions/runs/123'].update(fields)
        def job_change(index, **fields): return lambda seal, responses, manifest: original_jobs(responses)[index].update(fields)
        def image_run_as_builder(seal, responses, manifest):
            seal['signedManifestRunID'] = seal['tests']['origin']['runID'] = 456
        tests, run, jobs = 'Fresh Release tests of the exact signed build', 'Candidate run identity', 'Candidate job identity'
        foreign, signer, manifests = 'foreign signed build run', 'Original signed build did not pass', 'another source or execution'
        changes = {
            'tests-of-a-third-run': (seal_change(('tests', 'origin', 'runID'), 999), tests),
            'tests-of-the-image-run': (seal_change(('tests', 'origin', 'runID'), 456), tests),
            'tests-of-another-job': (seal_change(('tests', 'origin', 'jobID'), 99), 'tests differ from the signed build run'),
            'no-build-run': (seal_change(('signedManifestRunID',), None), 'names no signed build run'),
            'image-run-as-builder': (image_run_as_builder, 'contradicts what the image run'),
            'foreign-source': (run_change(head_sha='b' * 40), run), 'attempt-without-jobs': (run_change(run_attempt=2), 'Incomplete release job inventory'),
            'foreign-workflow': (run_change(path='.github/workflows/ci.yml'), run),
            'foreign-branch': (run_change(head_branch='main'), foreign),
            'foreign-actor': (run_change(actor={'login': 'someone'}), foreign),
            'unfinished': (run_change(status='in_progress'), foreign),
            'failed-tests': (job_change(0, conclusion='failure'), jobs),
            'tests-on-another-runner': (job_change(0, labels=['ubuntu-24.04']), jobs),
            'skipped-test-step': (job_change(0, steps=[]), 'tests differ from the signed build run'),
            'unrecorded-signature': (job_change(1, steps=[]), signer),
            'signed-in-another-run': (job_change(1, run_id=456), signer),
            'signed-on-another-runner': (job_change(1, labels=['ubuntu-24.04']), signer),
            'proof-outside-the-signing-job': (job_change(1, completed_at='2026-11-02T10:30:00Z'), 'attempt or expiry differs'),
            'other-manifest': (lambda seal, responses, manifest: manifest.update(appTreeSHA256='f' * 64), 'differs from its signed build record'),
            'manifest-of-another-run': (lambda seal, responses, manifest: manifest.update(runID=456), manifests)}
        with tempfile.TemporaryDirectory() as directory:
            bind, _, image_jobs = self.continued_image(Path(directory), 'signed_build_run_id')
            for name, (change, reason) in changes.items():
                with self.subTest(name), self.assertRaisesRegex(ValueError, reason):
                    bind(change)
            for name, steps in {'signed-itself': checkpoint.SIGNING_STEPS, 'neither': (),
                                'one-signing-step': (checkpoint.RESTORE_STEP, checkpoint.SIGNING_STEPS[0]),
                                'both': (checkpoint.RESTORE_STEP, *checkpoint.SIGNING_STEPS)}.items():
                def packaged(seal, responses, manifest):
                    image_jobs[0]['steps'] = [{'name': step, 'conclusion': 'success'} for step in steps]
                kept = image_jobs[0]['steps']
                with self.subTest(name), self.assertRaisesRegex(ValueError, 'contradicts what the image run'):
                    bind(packaged)
                image_jobs[0]['steps'] = kept
            bind()

    def test_release_stages_keep_all_acceptance_and_publication_guards(self):
        workflow = yaml.safe_load(WORKFLOW.read_text())
        jobs = workflow["jobs"]
        for job in jobs.values():
            if "runs-on" in job and job["runs-on"] != "ubuntu-24.04":
                self.assertIn(job["runs-on"], ("macrunner", "${{ vars.MACRUNNER_FALLBACK || 'macrunner' }}"))
            for key in ("env", "if", "runs-on", "timeout-minutes", "concurrency"):
                self.assertNotRegex(json.dumps(job.get(key)), r"\$\{\{[^}]*\b(?:runner|env|steps|job)\.", key)
        package = {step.get("name"): step for step in jobs["release"]["steps"]}
        for name in checkpoint.SIGNING_STEPS:
            self.assertEqual(package[name]["if"], "env.NGV_PARALLEL_CANDIDATE == 'true'")
        self.assertEqual(package[checkpoint.RESTORE_STEP]["if"], "env.NGV_PARALLEL_CANDIDATE != 'true'")
        names = [step.get("name") for step in jobs["release"]["steps"]]
        self.assertLess(names.index("Resolve version + mode"), names.index("Restore exact signed build"))
        self.assertIn('echo "NOTARY_STATE_DIR=$RUNNER_TEMP/release-notary-state" >> "$GITHUB_ENV"',
                      package["Resolve version + mode"]["run"])
        self.assertLess(names.index("Retain DMG before notarization"), names.index("Notarize and staple DMG"))
        self.assertEqual(names.index("Retain notarization submissions"), names.index("Notarize and staple DMG") + 1)
        for step in jobs["release"]["steps"][names.index("Retain notarization submissions") + 1:]:
            self.assertNotRegex(step.get("run", ""), r"notarize\.sh|bundle\.sh[^\n]*--notarize-")
        for name in ("Record DMG before notarization", "Retain DMG before notarization"):
            self.assertNotIn("if", package[name])
        self.assertEqual(package["Retain notarization submissions"]["if"],
                         "always() && (steps.signed-input.outcome == 'success' || steps.adopt-signed.outcome == 'success')")
        self.assertTrue(package["Retain notarization submissions"]["with"]["path"].endswith("/*.json"))
        for name in ("Notarize and staple downloadable format packs", "Notarize and staple app", "Notarize and staple DMG"):
            import notary_submission
            self.assertGreater(package[name]["timeout-minutes"] * 60, notary_submission.WAIT_BUDGET_SECONDS + 300)
        self.assertGreater(jobs['release']['timeout-minutes'], sum(package[name]['timeout-minutes'] for name in
            ("Notarize and staple downloadable format packs", "Notarize and staple app", "Notarize and staple DMG")))
        for name in ("Verify the exact DMG users install", "Transfer the verified installed DMG app for workspace acceptance",
                     "Bind the exact DMG for the external user journey", "Notarize and staple DMG"):
            self.assertNotIn("if", package[name])
            self.assertNotIn("continue-on-error", package[name])
        for name in ("bpy-runtime", "diagnostic-acceptance", "external-user-acceptance"):
            self.assertEqual(jobs[name]["needs"], ["release", "candidate-seal"])
            self.assertTrue(condition_enabled(jobs[name].get("if"), True, True))
        self.assertEqual(active_publication_steps(workflow, True, True), [])
        self.assertEqual(active_publication_steps(workflow, True, True, resumed=True), [])


if __name__ == "__main__":
    unittest.main()
