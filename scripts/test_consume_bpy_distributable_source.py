import copy
import hashlib
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
import urllib.error
import zipfile
from unittest.mock import patch

import consume_bpy_distributable_source as source


class QualifiedSourceConsumerTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.addCleanup(self.temporary.cleanup)
        self.sha = 'a' * 40
        self.public = {
            'filename': 'NexGenVideo-bpy-5.2.2-corresponding-source.tar',
            'manifestFilename': 'NexGenVideo-bpy-5.2.2-corresponding-source.manifest.json',
            'sha256': hashlib.sha256(b'original').hexdigest(), 'size': 8,
            'manifestSHA256': hashlib.sha256(b'{}').hexdigest(), 'releaseTag': 'v0.9.1',
            'producer': {'repository': source.REPOSITORY, 'workflowPath': '.github/workflows/ci-batch.yml',
                         'runID': 42, 'sourceSHA': 'b' * 40, 'jobID': 9, 'jobAttempt': 2,
                         'artifactID': 7, 'artifactName': 'managed-bpy-source-' + 'b' * 40,
                         'artifactDigest': 'sha256:' + 'c' * 64, 'artifactSize': 1000}}
        self.lock = {'distributionStatus': 'ready', 'distributionClosure': {'publicSourceAsset': self.public}}

    def test_pins_require_complete_original_provenance(self):
        self.assertEqual(source.public_asset(self.lock), self.public)
        for field, value in [('sha256', ''), ('size', True), ('producer', {})]:
            lock = copy.deepcopy(self.lock)
            lock['distributionClosure']['publicSourceAsset'][field] = value
            with self.subTest(field=field), self.assertRaises((KeyError, ValueError)):
                source.public_asset(lock)
        for field, value in [('repository', 'other/repo'), ('workflowPath', '.github/workflows/ci.yml'),
                             ('sourceSHA', 'tag'), ('artifactName', 'other'), ('jobID', True)]:
            lock = copy.deepcopy(self.lock)
            lock['distributionClosure']['publicSourceAsset']['producer'][field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                source.public_asset(lock)

    def receipt(self):
        return {'schema': source.SCHEMA, 'sourceSHA': self.sha, 'publicSourceAsset': copy.deepcopy(self.public),
                'origin': {'kind': 'actions', 'producer': copy.deepcopy(self.public['producer'])},
                'validation': {'archiveSHA256': self.public['sha256'],
                               'manifestSHA256': self.public['manifestSHA256']}}

    def test_handoff_cannot_replace_current_producer_pins_or_consumer_commit(self):
        original = self.receipt()
        source.require_receipt(original, self.public, self.sha)
        for change in ('sourceSHA', 'producer', 'manifest', 'extra'):
            receipt = copy.deepcopy(original)
            if change == 'sourceSHA': receipt['sourceSHA'] = 'e' * 40
            if change == 'producer': receipt['publicSourceAsset']['producer']['artifactID'] += 1
            if change == 'manifest': receipt['publicSourceAsset']['manifestSHA256'] = 'f' * 64
            if change == 'extra': receipt['extra'] = True
            with self.subTest(change=change), self.assertRaisesRegex(ValueError, 'receipt'):
                source.require_receipt(receipt, self.public, self.sha)

    def producer_metadata(self):
        producer = self.public['producer']
        run = {'id': 42, 'head_sha': producer['sourceSHA'], 'repository': {'full_name': source.REPOSITORY},
               'head_repository': {'full_name': source.REPOSITORY}, 'path': producer['workflowPath'],
               'event': 'workflow_dispatch', 'status': 'completed'}
        job = {'id': 9, 'run_id': 42, 'run_attempt': 2, 'head_sha': producer['sourceSHA'],
               'name': 'bpy-qualification / source', 'status': 'completed', 'conclusion': 'success',
               'labels': ['ubuntu-24.04'], 'started_at': '2026-10-19T10:00:00Z',
               'completed_at': '2026-10-19T10:10:00Z'}
        artifact = {'id': 7, 'name': producer['artifactName'], 'expired': False,
                    'workflow_run': {'id': 42, 'head_sha': producer['sourceSHA']},
                    'digest': producer['artifactDigest'], 'size_in_bytes': producer['artifactSize'],
                    'created_at': '2026-10-19T10:09:00Z', 'updated_at': '2026-10-19T10:09:30Z'}
        return run, artifact, job

    def test_original_source_must_be_successful_exact_job_artifact_and_attempt(self):
        run, artifact, job = self.producer_metadata()
        self.assertEqual(source.require_original_producer(self.public, run, [artifact], [job]), artifact)
        for change in ({'conclusion': 'failure'}, {'id': 10}, {'run_attempt': 3}, {'name': 'other / source'}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                source.require_original_producer(self.public, run, [artifact], [{**job, **change}])
        for change in ({'digest': 'sha256:' + 'd' * 64}, {'id': 8}, {'expired': True}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                source.require_original_producer(self.public, run, [{**artifact, **change}], [job])
        with self.assertRaises(ValueError):
            source.require_original_producer(self.public, {**run, 'path': '.github/workflows/ci.yml'}, [artifact], [job])

    def test_source_transfer_rejects_extra_duplicate_link_missing_or_oversized_members(self):
        wanted = [self.public['filename'], self.public['manifestFilename']]
        variants = [wanted + ['unexpected.json'], wanted + [wanted[0]], wanted[:-1], wanted]
        for index, names in enumerate(variants):
            payload = io.BytesIO()
            with zipfile.ZipFile(payload, 'w') as bundle:
                for name in names:
                    member = zipfile.ZipInfo(name)
                    if index == 3: member.external_attr = 0o120777 << 16
                    bundle.writestr(member, b'{}')
            target = self.root / str(index); target.mkdir()
            with self.subTest(index=index), self.assertRaises(ValueError):
                source.extract_original(payload, target, self.public)
        payload = io.BytesIO()
        with zipfile.ZipFile(payload, 'w') as bundle:
            bundle.writestr(wanted[0], b'oversized')
            bundle.writestr(wanted[1], b'{}')
        with self.assertRaises(ValueError): source.extract_original(payload, self.root, self.public)

    def test_both_public_hashes_are_required_before_distribution_validation(self):
        for name in (self.public['filename'], self.public['manifestFilename']):
            (self.root / self.public['filename']).write_bytes(b'original')
            (self.root / self.public['manifestFilename']).write_bytes(b'{}')
            source.require_pair(self.root, self.public)
            (self.root / name).write_bytes(b'corrupt')
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, 'public pins'):
                source.require_pair(self.root, self.public)

    def test_original_transfer_preserves_public_pair_without_reassembly(self):
        payload = io.BytesIO()
        with zipfile.ZipFile(payload, 'w') as bundle:
            bundle.writestr(self.public['filename'], b'original')
            bundle.writestr(self.public['manifestFilename'], b'{}')
            bundle.writestr('evidence.json', b'{}')
        source.extract_original(payload, self.root, self.public)
        archive, manifest = source.require_pair(self.root, self.public)
        self.assertEqual(archive.read_bytes(), b'original')
        self.assertEqual(manifest.read_bytes(), b'{}')
        self.assertEqual({p.name for p in self.root.iterdir()},
                         {self.public['filename'], self.public['manifestFilename']})

    def test_bad_published_bytes_never_fall_back_to_actions_or_produce_receipt(self):
        lock = self.root / 'lock.json'; lock.write_text(json.dumps(self.lock))
        destination = self.root / 'output'
        def corrupt_release(release, public, target):
            (target / public['filename']).write_bytes(b'corrupt!')
            (target / public['manifestFilename']).write_bytes(b'{}')
            return {'kind': 'release'}
        with patch.object(source, 'LOCK_PATH', lock), patch.object(source, 'released', return_value={'id': 1}), \
             patch.object(source, 'copy_release', side_effect=corrupt_release), \
             patch.object(source, 'copy_actions') as actions, patch.object(source, 'validate') as validator:
            with self.assertRaisesRegex(ValueError, 'public pins'):
                source.consume(destination, self.sha)
            actions.assert_not_called(); validator.assert_not_called()
        self.assertFalse((destination / source.RECEIPT).exists())

    def test_expired_unpublished_artifact_requires_explicit_requalification(self):
        run, artifact, job = self.producer_metadata()
        with patch.object(source, 'api', return_value=run), \
             patch.object(source, 'pages', return_value=[{**artifact, 'expired': True}]), \
             patch.object(source, 'download') as fetch:
            with self.assertRaisesRegex(ValueError, 'explicit source qualification rebuild'):
                source.copy_actions(self.public, self.root)
            fetch.assert_not_called()

    def handoff_fixture(self):
        self.public['producer']['jobAttempt'] = 1
        receipt = self.receipt()
        receipt['validation'].update(schema='nexgenvideo/bpy-distributable-source-validation/1',
            correspondenceComplete=True, noticeComplete=True, sources=144, notices=965)
        encoded = (json.dumps(receipt, indent=2, sort_keys=True) + '\n').encode()
        qualification = {'originalReceiptSHA256': hashlib.sha256(encoded).hexdigest(),
            'publicSourceAssetSHA256': source.canonical_sha(self.public),
            'validationSHA256': source.canonical_sha(receipt['validation'])}
        intake = self.root / 'intake'; intake.mkdir()
        path = intake / 'receipt.json'; path.write_bytes(encoded)
        run, artifact, job = self.producer_metadata()
        run['run_attempt'] = job['run_attempt'] = 1
        artifact['expires_at'] = '2099-01-01T00:00:00Z'
        origin = {'run': run, 'job': job, 'artifact': artifact}
        lock = self.root / 'lock.json'; lock.write_text(json.dumps(self.lock))
        environment = {'RUNNER_TEMP': str(self.root), 'GITHUB_WORKSPACE': str(intake),
            'GITHUB_RUN_ID': '55', 'GITHUB_RUN_ATTEMPT': '1', 'GITHUB_JOB': 'runtime'}
        def acquire(public, stage):
            (stage / public['filename']).write_bytes(b'original')
            (stage / public['manifestFilename']).write_bytes(b'{}')
            return copy.deepcopy(origin)
        return receipt, qualification, path, lock, environment, acquire

    def test_exact_original_handoff_reuses_semantics_after_fresh_pair_and_origin_acquisition(self):
        receipt, pins, intake, lock, environment, acquire = self.handoff_fixture()
        destination = self.root / 'output'
        with patch.dict(os.environ, environment), patch.object(source, 'LOCK_PATH', lock), \
                patch.object(source, 'QUALIFIED_HANDOFF', pins), patch.object(source, 'validate') as validate, \
                patch.object(source, 'released', return_value=None), \
                patch.object(source, 'acquire_source_pair', side_effect=acquire) as fetch:
            actual = source.consume(destination, self.sha, intake)
            proof = source.verify_reuse(destination, self.sha, self.root / 'evidence/source.json')
            self.assertEqual(actual['validation'], receipt['validation'])
            self.assertEqual(proof['validation'], receipt['validation'])
            self.assertEqual(proof['originEvidence']['artifact']['id'], self.public['producer']['artifactID'])
            self.assertFalse(proof['semanticSourceValidationPerformed'])
            self.assertEqual(proof['state'], 'REUSED')
            self.assertEqual(intake.read_bytes(), (json.dumps(receipt, indent=2, sort_keys=True) + '\n').encode())
            fetch.assert_called_once(); validate.assert_not_called()

    def test_handoff_rejects_unqualified_semantics_or_wrong_consumer_before_acquisition(self):
        receipt, pins, intake, lock, environment, acquire = self.handoff_fixture()
        changes = [('sourceSHA', 'c' * 40), ('validation', {**receipt['validation'], 'noticeComplete': False}),
            ('validation', {**receipt['validation'], 'sources': 145}), ('origin', {'kind': 'actions', 'producer': {}})]
        with patch.dict(os.environ, environment), patch.object(source, 'LOCK_PATH', lock), \
                patch.object(source, 'QUALIFIED_HANDOFF', pins), patch.object(source, 'validate') as validate, \
                patch.object(source, 'acquire_source_pair') as fetch:
            for key, value in changes:
                intake.write_text(json.dumps({**receipt, key: value}))
                with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                    source.consume(self.root / 'output', self.sha, intake)
            fetch.assert_not_called(); validate.assert_not_called()

    def test_handoff_receipt_and_output_parent_links_never_write_outside_owned_directory(self):
        receipt, pins, intake, lock, environment, acquire = self.handoff_fixture()
        outside = self.root / 'outside'; outside.mkdir(); sentinel = outside / 'receipt.json'; sentinel.write_bytes(b'preserve')
        destination = self.root / 'linked-receipt'; destination.mkdir()
        (destination / source.RECEIPT).symlink_to(sentinel)
        parent = self.root / 'linked-parent'; parent.symlink_to(outside, target_is_directory=True)
        with patch.dict(os.environ, environment), patch.object(source, 'LOCK_PATH', lock), \
                patch.object(source, 'QUALIFIED_HANDOFF', pins), patch.object(source, 'acquire_source_pair') as fetch:
            for target in (destination, parent / 'output'):
                with self.subTest(target=target), self.assertRaises(ValueError): source.consume(target, self.sha, intake)
            fetch.assert_not_called()
        self.assertEqual(sentinel.read_bytes(), b'preserve')
        self.assertFalse((outside / 'output').exists())

    def test_handoff_destination_replacement_during_acquisition_fails_before_pair_commit(self):
        receipt, pins, intake, lock, environment, acquire = self.handoff_fixture()
        destination = self.root / 'output'
        def replace(public, stage):
            result = acquire(public, stage)
            destination.rename(self.root / 'retired-output'); destination.mkdir()
            return result
        with patch.dict(os.environ, environment), patch.object(source, 'LOCK_PATH', lock), \
                patch.object(source, 'QUALIFIED_HANDOFF', pins), patch.object(source, 'validate') as validate, \
                patch.object(source, 'released', return_value=None), \
                patch.object(source, 'acquire_source_pair', side_effect=replace):
            with self.assertRaisesRegex(ValueError, 'replaced'): source.consume(destination, self.sha, intake)
            validate.assert_not_called()
        self.assertEqual(list(destination.iterdir()), [])
        self.assertTrue(intake.is_file())

    def test_reuse_verifier_rejects_changed_evidence_pair_or_linked_evidence_parent(self):
        receipt, pins, intake, lock, environment, acquire = self.handoff_fixture()
        destination = self.root / 'output'
        outside = self.root / 'outside'; outside.mkdir()
        linked = self.root / 'linked-evidence'; linked.symlink_to(outside, target_is_directory=True)
        with patch.dict(os.environ, environment), patch.object(source, 'LOCK_PATH', lock), \
                patch.object(source, 'QUALIFIED_HANDOFF', pins), patch.object(source, 'validate') as validate, \
                patch.object(source, 'released', return_value=None), \
                patch.object(source, 'acquire_source_pair', side_effect=acquire):
            source.consume(destination, self.sha, intake)
            path = destination / 'bpy-source-consumer-reused.json'; original = path.read_bytes(); proof = json.loads(original)
            for key, value in [('semanticSourceValidationPerformed', True), ('runID', '56'),
                    ('qualification', {}), ('originEvidence', {}), ('directoryAnchor', [])]:
                path.write_text(json.dumps({**proof, key: value}))
                with self.subTest(key=key), self.assertRaises(ValueError): source.verify_reuse(destination, self.sha)
            path.write_bytes(original)
            with self.assertRaises(ValueError): source.verify_reuse(destination, self.sha, linked / 'proof.json')
            (destination / self.public['filename']).write_bytes(b'corrupt!')
            with self.assertRaises(ValueError): source.verify_reuse(destination, self.sha)
            validate.assert_not_called()
        self.assertEqual(list(outside.iterdir()), [])

    def release(self, tag='v0.8.1', number=81, **changes):
        base = f'https://github.com/{source.REPOSITORY}/releases/download/{tag}/'
        assets = [{'name': self.public[name], 'size': size, 'digest': 'sha256:' + self.public[sha],
                   'browser_download_url': base + self.public[name]}
                  for name, size, sha in (('filename', 8, 'sha256'), ('manifestFilename', 2, 'manifestSHA256'))]
        return {'id': number, 'tag_name': tag, 'draft': False, 'prerelease': False,
                'published_at': '2026-12-01T00:00:00Z', 'assets': assets, **changes}

    def test_source_comes_from_the_public_release_that_carries_it_not_from_the_descriptor_tag(self):
        carrier = self.release()
        other = [{'name': 'NexGenVideo.dmg', 'size': 5}]
        changed = copy.deepcopy(carrier['assets']); changed[0]['digest'] = 'sha256:' + 'f' * 64
        listing = [self.release('v0.8.3', 83, draft=True), self.release('v0.8.3-rc.1', 82, prerelease=True),
                   self.release('plugins', 84), self.release('v0.8.2', 85, assets=other),
                   self.release('v0.8.2', 86, assets=carrier['assets'][:1]), self.release('v0.8.2', 87, assets=changed)]
        pages = {'/releases?per_page=30&page=1': [self.release('v0.7.0', 1, assets=other)] * 30,
                 '/releases?per_page=30&page=2': [*listing, carrier]}
        with patch.object(source, 'api', side_effect=pages.__getitem__):
            self.assertEqual(source.released(self.public), carrier)
        with patch.object(source, 'api', return_value=listing):
            self.assertIsNone(source.released(self.public))

    def test_a_build_after_the_first_publication_hands_its_release_source_on(self):
        receipt, pins, intake, lock, environment, acquire = self.handoff_fixture()
        carrier = self.release()
        payloads = {asset['browser_download_url']: data for asset, data in zip(carrier['assets'], (b'original', b'{}'))}
        with patch.dict(os.environ, environment), patch.object(source, 'LOCK_PATH', lock), \
                patch.object(source, 'QUALIFIED_HANDOFF', pins), patch.object(source, 'released', return_value=carrier), \
                patch.object(source.urllib.request, 'urlopen', side_effect=lambda url, timeout: io.BytesIO(payloads[url])), \
                patch.object(source, 'validate', return_value=receipt['validation']) as validate, \
                patch.object(source, 'acquire_source_pair') as actions, patch.object(source, 'copy_actions') as original:
            built = self.root / 'built'
            # A newer release carries the same pair; the check of a tag reads only that release.
            newer = self.release('v0.8.2', 82)
            tags = {'/releases/tags/v0.8.1': carrier, '/releases/tags/v0.8.3': self.release('v0.8.3', 83, assets=[])}
            with patch.object(source, 'released', return_value=newer), patch.object(source, 'api', side_effect=tags.__getitem__):
                published = source.consume(built, self.sha, published_tag='v0.8.1')
                with self.assertRaisesRegex(ValueError, 'does not carry'):
                    source.consume(self.root / 'wrong', self.sha, published_tag='v0.8.3')
            self.assertEqual(published['origin'], {'kind': 'release', 'tag': 'v0.8.1', 'releaseID': 81})
            checked = self.root / 'checked'
            source.consume(checked, self.sha, built / source.RECEIPT)
            proof = source.verify_reuse(checked, self.sha)
            self.assertEqual(proof['originEvidence']['release']['tag_name'], 'v0.8.1')
            path = checked / 'bpy-source-consumer-reused.json'
            for key, value in (('id', 82), ('draft', True), ('published_at', '2999-01-01T00:00:00Z')):
                path.write_text(json.dumps({**proof, 'originEvidence': {'release': {**proof['originEvidence']['release'], key: value}}}))
                with self.subTest(key=key), self.assertRaises(ValueError): source.verify_reuse(checked, self.sha)
            validate.assert_called_once(); actions.assert_not_called(); original.assert_not_called()

    def test_no_handoff_still_performs_fresh_semantic_validation(self):
        receipt, pins, intake, lock, environment, acquire = self.handoff_fixture()
        def copy_original(public, directory):
            acquire(public, directory)
            return receipt['origin']
        destination = self.root / 'output'
        with patch.dict(os.environ, environment), patch.object(source, 'LOCK_PATH', lock), \
                patch.object(source, 'released', return_value=None), patch.object(source, 'copy_actions', side_effect=copy_original), \
                patch.object(source, 'validate', return_value=receipt['validation']) as validate:
            source.consume(destination, self.sha)
            validate.assert_called_once()
        self.assertFalse((destination / 'bpy-source-consumer-reused.json').exists())

    def test_source_pair_commit_rejects_replaced_or_linked_destination_before_outside_writes(self):
        for changed in ('valid', 'replaced', 'linked', 'occupied', 'linked-parent'):
            with self.subTest(changed=changed), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary); stage = root / 'stage'; stage.mkdir()
                base = root / 'owned'; base.mkdir(); directory = base / 'sources'; directory.mkdir()
                outside = root / 'outside'; outside.mkdir()
                public = {'filename': 'source.tar', 'manifestFilename': 'manifest.json', 'size': 6,
                    'sha256': hashlib.sha256(b'source').hexdigest(), 'manifestSHA256': hashlib.sha256(b'manifest').hexdigest()}
                (stage / 'source.tar').write_bytes(b'source'); (stage / 'manifest.json').write_bytes(b'manifest')
                anchor = source.source_directory_identity(directory, base)
                if changed in ('replaced', 'linked'):
                    directory.rename(base / 'original')
                    directory.mkdir() if changed == 'replaced' else directory.symlink_to(outside, target_is_directory=True)
                elif changed == 'occupied': (directory / 'source.tar').write_bytes(b'occupied')
                elif changed == 'linked-parent':
                    base.rename(root / 'retired'); base.symlink_to(outside, target_is_directory=True)
                if changed == 'valid':
                    source.commit_source_pair(stage, directory, public, base, anchor)
                    self.assertEqual((directory / 'source.tar').read_bytes(), b'source')
                else:
                    with self.assertRaises((ValueError, FileExistsError)):
                        source.commit_source_pair(stage, directory, public, base, anchor)
                self.assertEqual(list(outside.iterdir()), [])

    def source_carrier_fixture(self, members=None):
        public = {'filename': 'NexGenVideo-bpy-5.2.2-corresponding-source.tar',
            'manifestFilename': 'NexGenVideo-bpy-5.2.2-corresponding-source.manifest.json',
            'sha256': hashlib.sha256(b'original').hexdigest(), 'size': 8,
            'manifestSHA256': hashlib.sha256(b'{}').hexdigest(), 'releaseTag': 'v1.8.0',
            'producer': {'repository': source.REPOSITORY, 'workflowPath': '.github/workflows/ci-batch.yml',
                'runID': 42, 'sourceSHA': 'b' * 40, 'jobID': 9, 'jobAttempt': 1, 'artifactID': 7,
                'artifactName': 'managed-bpy-source-' + 'b' * 40, 'artifactDigest': 'sha256:' + 'c' * 64,
                'artifactSize': 1000}}
        if members is None:
            members = {public['filename']: b'original', public['manifestFilename']: b'{}',
                'assembly-progress.json': b'{}', 'validation.json': b'{}', 'evidence.json': b'{}'}
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, 'w') as bundle:
            for name, data in members.items():
                bundle.writestr(name, data)
        payload = buffer.getvalue()
        sha = 'd' * 40
        selected = {'runID': 46, 'jobID': 143, 'artifactID': 16, 'sourceSHA': sha,
            'artifactName': 'managed-bpy-source-' + sha, 'bytes': len(payload),
            'sha256': hashlib.sha256(payload).hexdigest()}
        run = {'id': 46, 'head_sha': sha, 'workflow_id': 374856589, 'path': '.github/workflows/ci-batch.yml',
            'run_attempt': 1, 'event': 'workflow_dispatch', 'actor': {'login': 'iret77'}, 'status': 'completed',
            'repository': {'full_name': source.REPOSITORY}, 'head_repository': {'full_name': source.REPOSITORY}}
        job = {'id': 143, 'run_id': 46, 'head_sha': sha, 'run_attempt': 1, 'name': 'bpy-qualification / source',
            'labels': ['ubuntu-24.04'], 'status': 'completed', 'conclusion': 'success',
            'started_at': '2026-11-01T00:00:00Z', 'completed_at': '2026-11-01T01:00:00Z'}
        artifact = {'id': 16, 'name': 'managed-bpy-source-' + sha, 'digest': 'sha256:' + selected['sha256'],
            'size_in_bytes': len(payload), 'expired': False, 'workflow_run': {'id': 46, 'head_sha': sha},
            'created_at': '2026-11-01T00:30:00Z', 'updated_at': '2026-11-01T00:30:01Z',
            'expires_at': '2099-01-01T00:00:00Z'}
        pins = dict(source.QUALIFIED_HANDOFF, publicSourceAssetSHA256=source.canonical_sha(public))
        return public, payload, selected, {'run': run, 'job': job, 'artifact': artifact}, pins

    def test_source_pair_carrier_admits_only_the_exact_successful_qualification_rebuild(self):
        public, payload, selected, carrier, pins = self.source_carrier_fixture()
        acquired = '2026-11-02T00:00:00Z'
        mutations = [('run', 'path', '.github/workflows/release.yml'), ('run', 'head_sha', 'a' * 40),
            ('run', 'run_attempt', 2), ('run', 'event', 'push'), ('run', 'actor', {'login': 'other'}),
            ('run', 'status', 'in_progress'), ('run', 'head_repository', {'full_name': 'fork/nexgenvideo'}),
            ('job', 'name', 'release'), ('job', 'name', 'bpy-qualification / binary-evidence'),
            ('job', 'labels', ['macrunner']), ('job', 'labels', ['ubuntu-24.04', 'self-hosted']),
            ('job', 'conclusion', 'failure'), ('job', 'run_attempt', 2), ('job', 'id', 144),
            ('artifact', 'expired', True), ('artifact', 'name', 'NexGenVideo-1.8.0-artifact-only'),
            ('artifact', 'digest', 'sha256:' + '0' * 64), ('artifact', 'size_in_bytes', len(payload) + 1),
            ('artifact', 'workflow_run', {'id': 45, 'head_sha': selected['sourceSHA']}),
            ('artifact', 'created_at', '2026-10-31T23:59:59Z'), ('artifact', 'updated_at', '2026-11-01T01:00:01Z'),
            ('artifact', 'expires_at', acquired)]
        with patch.object(source, 'SOURCE_PAIR_CARRIER', selected), patch.object(source, 'QUALIFIED_HANDOFF', pins):
            source.verify_source_pair_carrier(copy.deepcopy(carrier), public, acquired)
            for section, key, changed in mutations:
                broken = copy.deepcopy(carrier); broken[section][key] = changed
                with self.subTest(section=section, key=key, changed=changed), self.assertRaises(ValueError):
                    source.verify_source_pair_carrier(broken, public, acquired)
            for broken, at, pinned in ((dict(carrier, receiptSHA256='e' * 64), acquired, public),
                    (carrier, '2026-11-01T00:59:59Z', public), (carrier, acquired, dict(public, sha256='0' * 64))):
                with self.subTest(keys=sorted(broken), at=at, pinned=pinned['sha256']), self.assertRaises(ValueError):
                    source.verify_source_pair_carrier(broken, pinned, at)

    def test_source_pair_carrier_acquisition_extracts_only_the_pinned_root_pair(self):
        public, _, _, _, _ = self.source_carrier_fixture()
        names = (public['filename'], public['manifestFilename'])
        for case in ('valid', 'tar-differs', 'expired', 'job-name', 'job-label', 'prefixed', 'extra', 'transport'):
            members = None
            if case == 'tar-differs':
                members = {names[0]: b'corrupt!', names[1]: b'{}', 'evidence.json': b'{}'}
            elif case == 'prefixed':
                members = {'bpy-source/' + names[0]: b'original', 'bpy-source/' + names[1]: b'{}',
                    'bpy-source/bpy-source-receipt.json': b'{}'}
            elif case == 'extra':
                members = {names[0]: b'original', names[1]: b'{}', 'verified-sources/source.tar.gz': b'x'}
            public, payload, selected, carrier, pins = self.source_carrier_fixture(members)
            if case == 'expired': carrier['artifact']['expired'] = True
            if case == 'job-name': carrier['job']['name'] = 'release'
            if case == 'job-label': carrier['job']['labels'] = ['macrunner']
            delivered = self.source_carrier_fixture({names[0]: b'original', names[1]: b'{}'})[1] if case == 'transport' else payload
            routes = {'actions/runs/46': carrier['run'], 'actions/jobs/143': carrier['job'],
                'actions/artifacts/16': carrier['artifact']}
            with self.subTest(case=case), tempfile.TemporaryDirectory() as temporary, \
                    patch.object(source, 'SOURCE_PAIR_CARRIER', selected), patch.object(source, 'QUALIFIED_HANDOFF', pins), \
                    patch.object(source, 'retrying_api', side_effect=lambda route: copy.deepcopy(routes[route])) as requests, \
                    patch.object(source, 'download', side_effect=lambda item, destination: destination.write_bytes(delivered)) as fetch:
                stage = Path(temporary) / 'stage'; stage.mkdir()
                if case != 'valid':
                    with self.assertRaises(ValueError): source.acquire_source_pair_carrier(public, stage)
                    if case in ('expired', 'job-name', 'job-label'): fetch.assert_not_called()
                    continue
                actual = source.acquire_source_pair_carrier(public, stage)
                self.assertEqual(actual, carrier)
                self.assertEqual(sorted(call.args[0] for call in requests.call_args_list), sorted(routes))
                self.assertEqual(fetch.call_args.args[0], carrier['artifact'])
                self.assertEqual({path.name for path in stage.iterdir()}, {*names, 'qualified-bpy-source-carrier.zip'})
                self.assertEqual((stage / names[0]).read_bytes(), b'original')
                self.assertEqual((stage / names[1]).read_bytes(), b'{}')

    def test_source_pair_carrier_metadata_survives_one_unavailable_github_answer(self):
        import retained_app_test_products as retained
        public, _, selected, carrier, pins = self.source_carrier_fixture()
        answers = {'runs/46': carrier['run'], 'jobs/143': carrier['job'], 'artifacts/16': carrier['artifact']}
        for failures, accepted in ((1, True), (3, False)):
            remaining = {route: failures for route in answers}
            def answer(request, timeout):
                route = request.full_url.split('/actions/')[1]
                if remaining[route]:
                    remaining[route] -= 1
                    raise urllib.error.HTTPError(request.full_url, 503, 'unavailable', {}, io.BytesIO())
                response = io.BytesIO(json.dumps(answers[route]).encode()); response.status = 200
                return response
            with self.subTest(failures=failures), patch.dict(os.environ, GH_TOKEN='fixture-token'), \
                    patch.object(source, 'SOURCE_PAIR_CARRIER', selected), patch.object(source, 'QUALIFIED_HANDOFF', pins), \
                    patch.object(retained.time, 'sleep'), patch('urllib.request.build_opener') as opener:
                opener.return_value.open.side_effect = answer
                if accepted:
                    self.assertEqual(source.source_pair_carrier_metadata(public), carrier)
                else:
                    with self.assertRaises(urllib.error.HTTPError): source.source_pair_carrier_metadata(public)

    def test_expired_original_source_is_replaced_only_by_the_recorded_rebuild_carrier(self):
        public, payload, selected, carrier, pins = self.source_carrier_fixture()
        producer = public['producer']
        run = {'id': 42, 'head_sha': producer['sourceSHA'], 'repository': {'full_name': source.REPOSITORY},
            'head_repository': {'full_name': source.REPOSITORY}, 'run_attempt': 1, 'status': 'completed',
            'event': 'workflow_dispatch', 'path': producer['workflowPath']}
        job = {'id': 9, 'run_id': 42, 'head_sha': producer['sourceSHA'], 'run_attempt': 1, 'status': 'completed',
            'conclusion': 'success', 'labels': ['ubuntu-24.04'], 'name': 'bpy-qualification / source',
            'started_at': '2026-10-19T17:33:18Z', 'completed_at': '2026-10-19T17:37:56Z'}
        routes = {'/actions/runs/42': run, 'actions/runs/46': carrier['run'], 'actions/jobs/143': carrier['job'],
            'actions/artifacts/16': carrier['artifact']}
        acquired = '2026-11-02T00:00:00Z'
        with tempfile.TemporaryDirectory() as temporary, patch.object(source, 'SOURCE_PAIR_CARRIER', selected), \
                patch.object(source, 'QUALIFIED_HANDOFF', pins), \
                patch.object(source, 'pages', side_effect=lambda path, key: [] if key == 'artifacts' else [job]), \
                patch.object(source, 'api', side_effect=lambda route: copy.deepcopy(routes[route])), \
                patch.object(source, 'retrying_api', side_effect=lambda route: copy.deepcopy(routes[route])), \
                patch.object(source, 'download', side_effect=lambda item, destination: destination.write_bytes(payload)):
            stage = Path(temporary) / 'stage'; stage.mkdir()
            evidence = json.loads(json.dumps(source.acquire_source_pair(public, stage)))
            self.assertEqual(evidence, {'run': run, 'job': job, 'sourceCarrier': carrier})
            source.verify_source_pair(stage, public)
            source.verify_source_origin(evidence, public, acquired)
            mutations = [dict(evidence, artifact=carrier['artifact']),
                dict(evidence, sourceCarrier=dict(carrier, receiptSHA256='e' * 64)),
                dict(evidence, sourceCarrier=dict(carrier, job=dict(carrier['job'], name='release'))),
                dict(evidence, sourceCarrier=dict(carrier, artifact=dict(carrier['artifact'], expired=True))),
                dict(evidence, job=dict(job, id=10))]
            for index, broken in enumerate(mutations):
                with self.subTest(index=index), self.assertRaises(ValueError):
                    source.verify_source_origin(broken, public, acquired)

    def test_original_acquisition_rejects_foreign_producer_failure_and_chronology(self):
        public = self.source_carrier_fixture()[0]
        producer, sha = public['producer'], 'b' * 40
        origin = {'run': {'id': 42, 'head_sha': sha, 'repository': {'full_name': source.REPOSITORY},
                'head_repository': {'full_name': source.REPOSITORY}, 'run_attempt': 1, 'status': 'completed',
                'event': 'workflow_dispatch', 'path': producer['workflowPath']},
            'job': {'id': 9, 'run_id': 42, 'head_sha': sha, 'run_attempt': 1, 'status': 'completed',
                'conclusion': 'success', 'labels': ['ubuntu-24.04'], 'name': 'bpy-qualification / source',
                'started_at': '2026-10-19T10:00:00Z', 'completed_at': '2026-10-19T10:10:00Z'},
            'artifact': {'id': 7, 'name': producer['artifactName'], 'digest': producer['artifactDigest'],
                'size_in_bytes': 1000, 'expired': False, 'workflow_run': {'id': 42, 'head_sha': sha},
                'created_at': '2026-10-19T10:09:00Z', 'updated_at': '2026-10-19T10:09:30Z',
                'expires_at': '2026-11-19T10:09:00Z'}}
        acquired = '2026-10-20T00:00:00Z'
        source.verify_source_origin(origin, public, acquired)
        for section, key, changed in [('run', 'head_sha', 'a' * 40), ('run', 'repository', {'full_name': 'other/repo'}),
                ('run', 'run_attempt', 2), ('job', 'name', 'unrelated'), ('job', 'conclusion', 'failure'),
                ('job', 'labels', ['macrunner']), ('artifact', 'digest', 'sha256:' + '0' * 64),
                ('artifact', 'expired', True), ('artifact', 'size_in_bytes', 1),
                ('artifact', 'created_at', '2026-10-19T10:11:00Z'), ('artifact', 'expires_at', acquired)]:
            broken = copy.deepcopy(origin); broken[section][key] = changed
            with self.subTest(section=section, key=key), self.assertRaises(ValueError):
                source.verify_source_origin(broken, public, acquired)



if __name__ == '__main__':
    unittest.main()
