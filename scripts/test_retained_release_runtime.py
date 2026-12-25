import copy
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import notarization_proof
import retained_release_runtime as runtime
from test_notarization_proof import APP_HASH, PACK_HASH, FakeTools, sample_proof

sys.path.insert(0, str(Path(__file__).parent / 'external-gui'))
import acceptance as journey
sys.path.pop(0)


class RetainedReleaseRuntimeTests(unittest.TestCase):
    def test_fresh_internal_workspace_requires_the_original_mounted_app_pack_and_transfer(self):
        pack = self.root / 'plugins/musicvideo.ngvpack'
        pack.mkdir(parents=True)
        (pack / 'payload').write_bytes(b'original pack')
        app = {'treeSHA256': 'a' * 64, 'CFBundleVersion': '141'}
        receipt = {'appTreeSHA256': app['treeSHA256'], 'archiveSHA256': 'b' * 64}
        mounted = {'app': app, 'archiveSHA256': receipt['archiveSHA256'],
                   'mountedPackTreeSHA256': journey.tree_sha256(pack)}
        with patch.object(journey, 'metadata', return_value=app), patch.object(runtime.subprocess, 'run') as commands, \
                patch.object(notarization_proof, 'verify_copy', return_value={}) as notarized:
            self.assertEqual(runtime.validate_app(self.root, self.source, receipt,
                             proof={'mountedInternalImage': mounted}), app)
            self.assertIn(['xcrun', 'stapler', 'validate', str(pack)], [call.args[0] for call in commands.call_args_list])
            self.assertEqual(notarized.call_args.args, (self.root / 'NexGenVideo.app', None))
            sealed = dict(mounted, notarization=notarization_proof.summary(sample_proof()))
            runtime.validate_app(self.root, self.source, receipt, proof={'mountedInternalImage': sealed})
            self.assertEqual(notarized.call_args.args[1], sealed['notarization'])
            for key, replacement in [('mountedPackTreeSHA256', 'c' * 64), ('archiveSHA256', 'd' * 64),
                                     ('app', dict(app, CFBundleVersion='140'))]:
                with self.subTest(key=key), self.assertRaisesRegex(ValueError, 'mounted internal DMG'):
                    runtime.validate_app(self.root, self.source, receipt,
                                         proof={'mountedInternalImage': dict(mounted, **{key: replacement})})

    def test_current_runtime_destinations_match_the_three_actual_callers(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary); workspace = root / 'workspace'; workspace.mkdir(); runner = root / 'runner'; runner.mkdir()
            env = {'GITHUB_ACTIONS': 'true', 'GITHUB_REPOSITORY': 'iret77/nexgenvideo',
                'GITHUB_RUN_ATTEMPT': '1', 'GITHUB_WORKSPACE': str(workspace), 'RUNNER_TEMP': str(runner)}
            for job, directory, base in [('analyze', workspace / '.build', workspace),
                    ('replay', runner / 'chat-replay', runner), ('acceptance', runner / 'settings-runtime', runner)]:
                with self.subTest(job=job), patch.dict(os.environ, env | {'GITHUB_JOB': job}), patch.object(runtime.sys, 'platform', 'darwin'):
                    self.assertEqual(runtime.runtime_destination(directory), base)
                    with self.assertRaises(ValueError): runtime.runtime_destination(base / 'unrelated')
                    for key, value in (('GITHUB_RUN_ATTEMPT', '2'), ('GITHUB_REPOSITORY', 'other/repo'), ('GITHUB_JOB', 'unknown')):
                        with patch.dict(os.environ, {key: value}), self.assertRaises(ValueError):
                            runtime.runtime_destination(directory)
                    directory.symlink_to(root, target_is_directory=True)
                    with self.assertRaises(ValueError): runtime.runtime_destination(directory)

    def test_app_without_a_mounted_image_still_verifies_its_original_pack_signature(self):
        pack = self.root / 'plugins/musicvideo.ngvpack'
        pack.mkdir(parents=True)
        app = {'treeSHA256': 'a' * 64}
        receipt = {'appTreeSHA256': 'a' * 64, 'archiveSHA256': 'b' * 64}
        with patch.object(journey, 'metadata', return_value=app), patch.object(runtime.subprocess, 'run') as commands, \
                patch.object(notarization_proof, 'verify_copy', return_value={}):
            self.assertEqual(runtime.validate_app(self.root, self.source, receipt, proof={}), app)
        self.assertEqual([call.args[0] for call in commands.call_args_list],
                         [['codesign', '--verify', '--deep', '--strict', str(self.root / 'NexGenVideo.app')],
                          ['codesign', '--verify', '--strict', str(pack)]])

    def setUp(self):
        self.source, self.harness, self.digest = 'a' * 40, 'c' * 40, 'b' * 64
        self.run = dict(id=12, head_sha=self.source, path='.github/workflows/release.yml',
                        event='workflow_dispatch', status='completed', run_attempt=1,
                        repository=dict(full_name='iret77/nexgenvideo'))
        self.jobs = dict(total_count=1, jobs=[dict(id=56, name='release', status='completed', conclusion='success',
                        run_id=12, run_attempt=1, head_sha=self.source,
                        started_at='2026-11-02T20:20:00Z', completed_at='2026-11-02T20:51:00Z')])
        self.artifact = dict(id=34, name='workspace-ui-app', expired=False, digest='sha256:' + self.digest,
                        workflow_run=dict(id=12, head_sha=self.source), created_at='2026-11-02T20:47:00Z',
                        updated_at='2026-11-02T20:48:00Z', expires_at='2099-01-01T00:00:00Z')
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def bind(self, changed='scripts/retained_release_runtime.py\0'):
        with patch.object(runtime, 'api', side_effect=[self.run, self.jobs, self.artifact]), \
             patch.object(runtime.subprocess, 'run') as command, \
             patch.object(runtime.subprocess, 'check_output', side_effect=[changed.encode(), self.harness]):
            artifact, proof = runtime.bind(12, self.source, 34, self.digest)
        self.assertTrue(all(call.kwargs.get('check') for call in command.call_args_list))
        return artifact, proof

    def test_exact_release_artifact_keeps_product_and_harness_provenance_separate(self):
        artifact, proof = self.bind()
        self.assertEqual(artifact, self.artifact)
        self.assertEqual(proof['productSourceSHA'], self.source)
        self.assertEqual(proof['harnessSourceSHA'], self.harness)
        self.assertEqual((proof['producerRunID'], proof['producerAttempt'], proof['producerJobID']), (12, 1, 56))
        self.assertEqual(proof['changedHarnessPaths'], ['scripts/retained_release_runtime.py'])

    def test_incomplete_or_invalid_selectors_fail_before_any_lookup(self):
        for values in ((0, self.source, 34, self.digest), (12, '', 34, self.digest),
                       (12, self.source, 0, self.digest), (12, self.source, 34, 'invalid')):
            with self.subTest(values=values), patch.object(runtime, 'api') as api, self.assertRaises(ValueError):
                runtime.bind(*values)
            api.assert_not_called()

    def test_product_lockfile_and_runtime_changes_cannot_reuse_the_app(self):
        for path in ('Sources/NexGenVideo/App/NexGenVideoApp.swift', 'Package.resolved', 'scripts/bundle.sh',
                     'scripts/bpy_runtime_acceptance.py', 'Runtime/bpy/manifest.json'):
            with self.subTest(path=path), self.assertRaises(ValueError):
                self.bind(path + '\0')

    def test_foreign_artifact_or_unfinished_release_job_is_rejected(self):
        for key, value in (('name', 'NexGenVideo-app'), ('expired', True), ('digest', 'sha256:' + 'f' * 64),
                           ('workflow_run', dict(id=13, head_sha=self.source))):
            original = copy.deepcopy(self.artifact)
            self.artifact[key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                self.bind()
            self.artifact = original
        self.jobs['jobs'][0]['status'] = 'in_progress'
        with self.assertRaises(ValueError):
            self.bind()

    def test_dirty_checkout_and_unrelated_history_stop_before_artifact_access(self):
        for position in (0, 1):
            results = [None] * position + [subprocess.CalledProcessError(1, ['git'])]
            with self.subTest(position=position), patch.object(runtime, 'api') as api, \
                 patch.object(runtime.subprocess, 'run', side_effect=results), self.assertRaises(subprocess.CalledProcessError):
                runtime.bind(12, self.source, 34, self.digest)
            api.assert_not_called()

    def transfer(self, archive, *, broken=False):
        payload = b'exact original runtime archive'
        receipt = dict(schema='nexgenvideo/workspace-ui-input/1', sourceSHA=self.source,
                       archiveSHA256=hashlib.sha256(payload).hexdigest(), appTreeSHA256='d' * 64)
        with zipfile.ZipFile(archive, 'w') as bundle:
            bundle.writestr('workspace-ui.tar.gz', payload + (b'changed' if broken else b''))
            bundle.writestr('workspace-ui-input.json', json.dumps(receipt))
            bundle.writestr('bpy-source-receipt.json', '{}')

    def test_restore_refuses_non_ci_or_non_macos_before_downloading(self):
        for platform, actions in (('linux', 'true'), ('darwin', 'false')):
            with self.subTest(platform=platform, actions=actions), patch.object(runtime.sys, 'platform', platform), \
                 patch.dict(os.environ, GITHUB_ACTIONS=actions), patch.object(runtime, 'download') as download, \
                 self.assertRaises(ValueError):
                runtime.restore(self.artifact, {}, self.root / 'runtime')
            download.assert_not_called()

    def replay(self):
        """The registered replay job, its destination and a proof bound to the original artifact."""
        environment = {'GITHUB_ACTIONS': 'true', 'GITHUB_REPOSITORY': 'iret77/nexgenvideo', 'GITHUB_JOB': 'replay',
                       'GITHUB_RUN_ATTEMPT': '1', 'GITHUB_WORKSPACE': str(self.root / 'workspace'), 'RUNNER_TEMP': str(self.root)}
        return environment, self.root / 'chat-replay', dict(
            productSourceSHA=self.source, runtimeArtifactID=34, runtimeArtifactSHA256=self.digest, producerRunID=12)

    def test_restore_rejects_a_transfer_other_than_the_bound_original(self):
        environment, directory, original = self.replay()
        for key, value in (('runtimeArtifactID', 35), ('runtimeArtifactSHA256', 'f' * 64), ('producerRunID', 13)):
            with self.subTest(key=key), patch.object(runtime.sys, 'platform', 'darwin'), patch.dict(os.environ, environment), \
                    patch.object(runtime, 'download') as download, self.assertRaises(ValueError):
                runtime.restore(self.artifact, original | {key: value}, directory)
            download.assert_not_called()

    def test_restore_checks_archive_and_app_tree_before_publishing_proof(self):
        environment, directory, proof = self.replay()
        identity = dict(treeSHA256='d' * 64, executableSHA256='e' * 64)
        with patch.object(runtime.sys, 'platform', 'darwin'), patch.dict(os.environ, environment), \
             patch.object(runtime, 'download', side_effect=lambda artifact, archive: self.transfer(archive)), \
             patch.object(runtime.subprocess, 'run') as command, \
             patch.object(runtime, 'validate_app', return_value=identity) as validate:
            runtime.restore(self.artifact, proof, directory)
        self.assertEqual(proof['appTreeSHA256'], 'd' * 64)
        self.assertEqual(proof['executableSHA256'], 'e' * 64)
        self.assertEqual(command.call_args.args[0][0:2], ['tar', '-xzf'])
        self.assertTrue(command.call_args.kwargs['check'])
        validate.assert_called_once()

    def test_changed_archive_or_preexisting_app_fails_before_extraction(self):
        environment, directory, proof = self.replay()
        for broken in (True, False):
            shutil.rmtree(directory.with_name('chat-replay-retained-transfer'), ignore_errors=True)
            if not broken: (directory / 'NexGenVideo.app').mkdir(parents=True)
            with self.subTest(broken=broken), patch.object(runtime.sys, 'platform', 'darwin'), \
                 patch.dict(os.environ, environment), \
                 patch.object(runtime, 'download', side_effect=lambda artifact, archive: self.transfer(archive, broken=broken)), \
                 patch.object(runtime.subprocess, 'run') as command, self.assertRaises(ValueError):
                runtime.restore(self.artifact, dict(proof), directory)
            command.assert_not_called()

    def test_followups_skip_app_compilation_and_report_the_original_product_source(self):
        root = Path(__file__).resolve().parents[1]
        chat = (root / '.github/workflows/chat-hang-replay.yml').read_text()
        audio = (root / '.github/workflows/private-example-analysis.yml').read_text()
        for workflow in (chat, audio):
            self.assertIn("inputs.runtime_artifact == '' && inputs.runtime_run_id == ''", workflow)
            self.assertIn('retained_release_runtime.py bind', workflow)
            self.assertIn('retained_release_runtime.py restore', workflow)
            self.assertIn('--artifact-sha256 "$ORIGINAL_DIGEST"', workflow)
        self.assertIn('NGV_GIT_COMMIT: ${{ inputs.runtime_source_sha || github.sha }}', audio)
        self.assertIn("'harnessSHA': os.environ['GITHUB_SHA']", audio)

    def test_dmg_only_workspace_app_is_proven_by_its_ticket_hashes_and_release_signature(self):
        app = self.root / 'NexGenVideo.app'
        app.mkdir()
        pack = self.root / 'plugins/musicvideo.ngvpack'
        pack.mkdir(parents=True)
        identity = {'treeSHA256': 'a' * 64}
        record = notarization_proof.summary(sample_proof())
        receipt = {'appTreeSHA256': 'a' * 64, 'archiveSHA256': 'b' * 64}
        released = {'notarization': record, 'archiveSHA256': 'b' * 64, 'mountedAppTreeSHA256': 'a' * 64}
        def validate(tools, proof):
            with patch.object(journey, 'metadata', return_value=identity), patch.object(runtime.subprocess, 'run'), \
                    patch.object(notarization_proof, 'run', side_effect=tools), patch('builtins.print'):
                return runtime.validate_app(self.root, self.source, receipt, proof=proof)
        hashes = {'NexGenVideo.app': APP_HASH, 'musicvideo.ngvpack': PACK_HASH}
        tools = FakeTools(self.root, dict(hashes))
        proof = {'releaseNotarization': released}
        self.assertEqual(validate(tools, proof), identity)
        self.assertEqual(proof['appNotarization']['cdhash'], APP_HASH)
        self.assertEqual(proof['appNotarization']['packCDHash'], PACK_HASH)
        self.assertFalse(proof['appNotarization']['stapledApp'])
        self.assertFalse(any(call[0] == 'spctl' for call in tools.calls))
        for name in ('other-hash', 'other-pack', 'other-team', 'unstapled-legacy', 'other-archive'):
            with self.subTest(name), self.assertRaises(ValueError):
                tools = FakeTools(self.root, dict(hashes, **{'NexGenVideo.app': '7' * 40} if name == 'other-hash' else
                                                  {'musicvideo.ngvpack': '6' * 40} if name == 'other-pack' else {}))
                if name == 'other-team': tools.team = 'OTHERTEAM1'
                case = {'releaseNotarization': dict(released, archiveSHA256='c' * 64)} if name == 'other-archive' else (
                    {} if name == 'unstapled-legacy' else {'releaseNotarization': released})
                validate(tools, case)
        tools = FakeTools(self.root, dict(hashes))
        tools.stapled.add(str(app))
        self.assertEqual(validate(tools, {}), identity)

    def test_sealed_release_binds_its_producer_notarization(self):
        import io
        record = notarization_proof.summary(sample_proof())
        producer = {'sourceSHA': self.source, 'runID': '12', 'dmgSHA256': record['dmgSHA256'], 'archiveSHA256': 'b' * 64,
                    'mountedAppTreeSHA256': 'a' * 64, 'notarization': record}
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, 'w') as bundle:
            bundle.writestr('release-workspace-producer.json', json.dumps(producer))
        data = stream.getvalue()
        item = dict(self.artifact, id=35, name='release-workspace-producer', size_in_bytes=len(data),
                    digest='sha256:' + hashlib.sha256(data).hexdigest())
        self.jobs = dict(total_count=2, jobs=[*self.jobs['jobs'], dict(id=57, name='candidate-seal', status='completed',
                         conclusion='success', run_id=12, run_attempt=1, head_sha=self.source)])
        for changed in ('valid', 'source', 'summary'):
            with self.subTest(changed=changed):
                value = dict(producer, sourceSHA='f' * 40) if changed == 'source' else (
                    dict(producer, notarization=sample_proof()) if changed == 'summary' else producer)
                stream = io.BytesIO()
                with zipfile.ZipFile(stream, 'w') as bundle:
                    bundle.writestr('release-workspace-producer.json', json.dumps(value))
                data = stream.getvalue()
                item.update(size_in_bytes=len(data), digest='sha256:' + hashlib.sha256(data).hexdigest())
                inventory = {'total_count': 1, 'artifacts': [{'id': 35}]}
                with patch.object(runtime, 'api', side_effect=[self.run, self.jobs, self.artifact, inventory, item]), \
                        patch.object(runtime, 'download', side_effect=lambda artifact, path: path.write_bytes(data)), \
                                   patch.object(runtime.subprocess, 'run'), \
                        patch.object(runtime.subprocess, 'check_output', side_effect=[b'scripts/retained_release_runtime.py\0', self.harness]):
                    if changed == 'valid':
                        _, proof = runtime.bind(12, self.source, 34, self.digest)
                        self.assertEqual(proof['releaseNotarization']['notarization'], record)
                        self.assertEqual(proof['releaseNotarization']['producerArtifactID'], 35)
                    else:
                        with self.assertRaises(ValueError):
                            runtime.bind(12, self.source, 34, self.digest)

    def test_changed_app_tree_or_failed_signature_cannot_be_accepted(self):
        (self.root / 'plugins/musicvideo.ngvpack').mkdir(parents=True)
        identity = dict(treeSHA256='d' * 64)
        with patch.object(journey, 'metadata', return_value=identity), \
             patch.object(runtime.subprocess, 'run') as command, self.assertRaises(ValueError):
            runtime.validate_app(self.root, self.source, dict(appTreeSHA256='f' * 64))
        command.assert_not_called()
        with patch.object(journey, 'metadata', return_value=identity), \
             patch.object(runtime.subprocess, 'run', side_effect=subprocess.CalledProcessError(1, ['codesign'])), \
             self.assertRaises(subprocess.CalledProcessError):
            runtime.validate_app(self.root, self.source, dict(appTreeSHA256='d' * 64))


if __name__ == '__main__':
    unittest.main()
