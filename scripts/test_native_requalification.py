import hashlib
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import zipfile

import native_requalification as requalification
import workspace_native_ci as native

ORIGIN = 51637214632
HEAD = 'a' * 40
VALIDATORS = 'b' * 40
ENTRY = {'id': 'frames-100', 'case': 'frames', 'scale': 1.0}


def zipped(files):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, 'w') as bundle:
        for name, data in files.items():
            bundle.writestr(name, data)
    return buffer.getvalue()


class FakeGitHub:
    """Serves an origin run, its jobs and artifacts with real digests over their bytes."""

    def __init__(self):
        self.run_record = {'id': ORIGIN, 'repository': {'full_name': requalification.REPOSITORY},
                           'path': requalification.WORKFLOW, 'event': 'workflow_dispatch', 'status': 'completed',
                           'head_sha': HEAD, 'run_attempt': 1}
        self.job_list = [{'name': 'build', 'conclusion': 'success', 'status': 'completed', 'run_attempt': 1,
                          'head_sha': HEAD},
                         {'name': 'Native lane 1', 'conclusion': 'failure', 'status': 'completed', 'run_attempt': 1,
                          'head_sha': HEAD, 'id': 77}]
        self.blobs, self.listing = {}, []

    def publish(self, name, data, **fields):
        artifact = dict({'id': len(self.listing) + 1, 'name': name, 'expired': False,
                         'digest': 'sha256:' + hashlib.sha256(data).hexdigest(),
                         'workflow_run': {'id': ORIGIN, 'head_sha': HEAD}}, **fields)
        self.listing.append(artifact)
        self.blobs[artifact['id']] = data
        return artifact

    def run(self, run_id):
        return self.run_record

    def artifacts(self, run_id):
        return self.listing

    def jobs(self, run_id):
        return self.job_list

    def download(self, artifact, archive):
        data = self.blobs[artifact['id']]
        if 'sha256:' + hashlib.sha256(data).hexdigest() != artifact['digest']:
            raise ValueError('The GitHub artifact digest does not match its exact bytes')
        archive.write_bytes(data)


class RequalificationTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.root = Path(self.directory.name)
        self.use(ENTRY)

    def use(self, entry):
        """An origin run whose single lane planned `entry`."""
        self.entry = entry
        self.github = FakeGitHub()
        self.plan = {'lanes': [{'lane': 1, 'entries': [entry]}], 'matrix': {'include': [entry]}, 'batch': False}
        plan_bytes = json.dumps(self.plan).encode()
        self.identity = {'schema': 'nexgenvideo/native-input/1', 'sourceSHA': HEAD, 'runtimeRunID': ORIGIN,
                         'runtimeArtifactName': 'workspace-ui-app', 'runtimeReceiptsArtifactID': 5,
                         'planSHA256': hashlib.sha256(plan_bytes).hexdigest()}
        self.identity_bytes = json.dumps(self.identity).encode()
        self.plan_bytes = plan_bytes
        self.github.publish(f'native-input-{ORIGIN}-1', zipped({'identity.json': self.identity_bytes,
                                                                 'plan.json': plan_bytes}))

    def tearDown(self):
        self.directory.cleanup()

    def lane(self, *, app_exit=0, driver_exit=1, events=None, log_events=None, identity=None, name='native-lane-1-a1',
             attempt=1, extra=None, result_fields=None, **fields):
        """A lane artifact built with the harness's own evidence archiver."""
        evidence, publication = self.root / 'evidence', self.root / 'publication'
        for path in (evidence, publication):
            if path.exists():
                import shutil
                shutil.rmtree(path)
        evidence.mkdir()
        case, entry_id, section = self.entry['case'], self.entry['id'], self.entry.get('section')
        rows = log_events if log_events is not None else [{'event': 'started', 'case': case, 'scale': 1.0},
                                                          {'event': 'completed', 'case': case, 'scale': 1.0}]
        (evidence / 'scale-100.log').write_text('\n'.join(json.dumps(row) for row in rows) + '\n')
        (evidence / 'case-result.json').write_text(json.dumps({
            'schema': 'nexgenvideo/native-case/1', 'case': case, 'scale': 1.0, 'identity': identity or self.identity,
            'completed': False, 'exitCode': app_exit, 'events': rows if events is None else events, 'processID': 7,
            **({'section': section} if section else {}), **(result_fields or {})}))
        for path, data in (extra or {}).items():
            (evidence / path).parent.mkdir(parents=True, exist_ok=True)
            (evidence / path).write_text(data)
        identity_file = self.root / 'identity.json'
        identity_file.write_text(json.dumps(identity or self.identity))
        with mock.patch.dict(os.environ, GITHUB_RUN_ID=str(ORIGIN), GITHUB_RUN_ATTEMPT=str(attempt)):
            native.archive_evidence(evidence, identity_file, case, 1.0, publication / entry_id, section)
        manifest = publication / entry_id / 'evidence-manifest.json'
        record = {'schema': 'nexgenvideo/native-lane/1', 'lane': 1, 'runID': ORIGIN, 'attempt': attempt,
                  'identitySHA256': hashlib.sha256(self.identity_bytes).hexdigest(),
                  'planSHA256': hashlib.sha256(self.plan_bytes).hexdigest(), 'entries': [
            {'id': entry_id, 'case': case, 'scale': 1.0, 'exitCode': driver_exit,
             'manifestSHA256': native.sha(manifest), **({'section': section} if section else {})}]}
        self.github.publish(name, zipped({
            'lane-result.json': json.dumps(record),
            entry_id + '/evidence.tar.gz': (publication / entry_id / 'evidence.tar.gz').read_bytes(),
            entry_id + '/evidence-manifest.json': manifest.read_bytes()}), **fields)

    def run_requalification(self, accept=True):
        with mock.patch('workspace_native_evidence.validate_case', return_value=(accept, [])), \
                mock.patch('workspace_native_case.validate_processes', return_value=True):
            return requalification.requalify(ORIGIN, self.root / 'out', self.github, VALIDATORS)

    def state(self, report):
        return {row['id']: row['completed'] for row in report['results']}

    def test_evidence_of_a_cleanly_finished_app_turns_green_with_the_new_validators(self):
        self.lane()
        report = self.run_requalification()
        self.assertEqual(self.state(report), {'frames-100': True})
        self.assertTrue(report['completed'])
        self.assertEqual(report['requalification'], {'schema': requalification.SCHEMA, 'originRunID': ORIGIN,
                                                     'originAttempt': 1, 'originCommit': HEAD,
                                                     'validatorCommit': VALIDATORS})
        self.assertEqual(report['identity'], self.identity)

    def test_a_section_entry_is_judged_by_the_validator_of_its_section(self):
        self.use({'id': 'performance.film-100', 'case': 'performance', 'section': 'film', 'scale': 1.0})
        self.lane()
        with mock.patch('production_section_evidence.validate_section', return_value=(True, [])) as section, \
                mock.patch('workspace_native_evidence.validate_case', return_value=(False, [])), \
                mock.patch('workspace_native_case.validate_processes', return_value=True):
            report = requalification.requalify(ORIGIN, self.root / 'out', self.github, VALIDATORS)
        self.assertEqual(self.state(report), {'performance.film-100': True})
        self.assertEqual(section.call_args.args[:2], ('performance', 'film'))
        # Evidence recorded for another section of the same case stays red.
        self.use({'id': 'performance.film-100', 'case': 'performance', 'section': 'film', 'scale': 1.0})
        self.lane(result_fields={'section': 'take'})
        with mock.patch('production_section_evidence.validate_section', return_value=(True, [])):
            self.assertEqual(self.state(self.run_requalification()), {'performance.film-100': False})

    def test_the_new_validators_still_decide(self):
        self.lane()
        self.assertEqual(self.state(self.run_requalification(accept=False)), {'frames-100': False})

    def test_an_app_that_did_not_exit_cleanly_stays_red(self):
        for app_exit in (1, 124, -11, None):
            with self.subTest(app_exit=app_exit):
                self.github.listing = self.github.listing[:1]
                self.lane(app_exit=app_exit)
                report = self.run_requalification()
                self.assertEqual(self.state(report), {'frames-100': False})
                self.assertIn('app process did not exit 0', ' '.join(report['errors']))

    def test_a_stopped_driver_stays_red(self):
        self.lane(driver_exit=124)
        self.assertEqual(self.state(self.run_requalification()), {'frames-100': False})

    def test_recorded_events_that_differ_from_the_log_stay_red(self):
        self.lane(events=[{'event': 'completed', 'case': 'frames', 'scale': 1.0}])
        self.assertEqual(self.state(self.run_requalification()), {'frames-100': False})

    def test_a_failed_driver_a_crash_or_another_observed_exit_stays_red(self):
        for fields in ({'result_fields': {'error': 'client.finish failed'}},
                       {'extra': {'crash-reports/0-NexGenVideo.ips': 'crash'}},
                       {'extra': {'dialogs-frames/crash-reports/0-NexGenVideo.ips': 'crash'}},
                       {'extra': {'dialogs-frames/dialog-native-exit-7.json': json.dumps({'pid': 7, 'returncode': -6})}},
                       {'events': []}):
            with self.subTest(fields=fields):
                self.github.listing = self.github.listing[:1]
                self.lane(**fields)
                self.assertEqual(self.state(self.run_requalification()), {'frames-100': False})

    def test_a_lane_job_only_copied_by_a_rerun_keeps_its_original_attempt(self):
        self.github.run_record['run_attempt'] = 2
        self.github.job_list.append({'name': 'Native lane 1', 'conclusion': 'failure', 'status': 'completed',
                                     'run_attempt': 2, 'head_sha': HEAD, 'id': 78})
        self.lane()
        report = self.run_requalification()
        self.assertEqual(self.state(report), {'frames-100': True})
        self.assertEqual(report['results'][0]['originAttempt'], 1)

    def test_evidence_of_another_runtime_stays_red(self):
        self.lane(identity=dict(self.identity, runtimeRunID=1))
        self.assertEqual(self.state(self.run_requalification()), {'frames-100': False})

    def test_a_missing_expired_or_changed_lane_artifact_stays_red(self):
        for change in ('missing', 'expired', 'digest', 'run'):
            with self.subTest(change=change):
                self.github.listing = self.github.listing[:1]
                if change == 'missing':
                    pass
                elif change == 'expired':
                    self.lane(expired=True)
                elif change == 'digest':
                    self.lane(digest='sha256:' + '0' * 64)
                else:
                    self.lane(workflow_run={'id': 1, 'head_sha': HEAD})
                report = self.run_requalification()
                self.assertEqual(self.state(report), {'frames-100': False})
                self.assertTrue(report['errors'])

    def test_an_origin_of_another_workflow_or_without_its_own_build_is_refused(self):
        self.lane()
        for change in ({'path': '.github/workflows/ci-batch.yml'}, {'status': 'in_progress'}):
            with self.subTest(change=change), mock.patch.dict(self.github.run_record, change):
                with self.assertRaises(ValueError):
                    self.run_requalification()
        self.github.job_list[0]['conclusion'] = 'skipped'
        with self.assertRaises(ValueError):
            self.run_requalification()

    def test_an_origin_that_tested_a_supplied_app_is_refused(self):
        self.github.listing.clear()
        identity = dict(self.identity, schema='nexgenvideo/native-input/2', retainedRelease={})
        self.github.publish(f'native-input-{ORIGIN}-1', zipped({'identity.json': json.dumps(identity),
                                                                 'plan.json': json.dumps(self.plan)}))
        with self.assertRaises(ValueError):
            self.run_requalification()


if __name__ == '__main__':
    unittest.main()
