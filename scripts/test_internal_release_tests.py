import copy
import itertools
import os
import unittest
from unittest.mock import patch

import internal_release_tests as internal
from run_macos_tests import VerificationError
from test_candidate_seal import archived, job, RUN, SOURCE, SUITE

HEAD, TREE, TEST_RUN = 'b' * 40, 'c' * 40, 300
IDENTITY = dict(version='1.8.0', build='175', sourceSHA=SOURCE)


def completed_job(name, run, head, steps):
    result = job(name, 19, run_id=run, steps=steps)
    result['head_sha'] = head
    for step in result['steps']:
        step['status'] = 'completed'
    return result


class InternalReleaseTests(unittest.TestCase):
    def setUp(self):
        self.inputs = dict(schema='internal-test-inputs/v1', prRunID=200, runID=TEST_RUN, attempt=1,
                           sourceSHA=HEAD, checkoutSHA='e' * 40, treeSHA=TREE, toolchain={'sdk': 'current'},
                           version='1.8.0', build='175')
        self.original = copy.deepcopy(self.inputs)
        counts = dict(xctest=2, swiftTesting=2)
        self.suite = dict(SUITE, sourceSHA=HEAD, serialAppTests=True, testExecutions=8,
                          phases=[dict(name=name, status='verified-execution') for name in
                                  ('xctest', 'engine-swift-testing', 'app-swift-testing')],
                          combinedFrameworks=dict(passed=True, failures=[], startedRuns=counts, completedRuns=counts))
        self.run = dict(id=TEST_RUN, status='completed', conclusion='success', actor={'login': 'iret77'})
        self.tester = completed_job('release-tests', TEST_RUN, HEAD, [
            'Bind original internal test inputs', 'Resolve the locked release dependencies', 'Bump version',
            'Build the exact release test configuration', 'Stage release test runtime inputs', internal.TEST_STEP,
            'Verify release tests did not mutate tracked source', 'Retain the Release test result for the candidate seal',
            'Retain original internal test inputs'])
        self.jobs = [self.tester, job('release-gate', 2, conclusion='skipped'), job('release', 3, conclusion='skipped')]

    def bind(self):
        origin = dict(artifactID=2, jobID=19, sha256='d' * 64)
        records = [({'internal-test-inputs.json': self.original}, origin),
                   ({'suite.json': self.suite}, dict(origin, artifactID=3))]
        with patch('verified_pr_source_checks.api', return_value={'head_sha': HEAD}), \
                patch.object(internal, 'release_run', return_value=(self.run, self.jobs)) as release, \
                patch.object(internal, 'acquire', side_effect=archived(records)):
            proof = internal.bind(self.inputs, SOURCE, RUN)
            release.assert_called_once_with(TEST_RUN, HEAD)
            return proof

    def test_only_original_internal_mode_is_eligible(self):
        request = dict(version='1.8.0', verified_pr_run_id='200', dry_run='true', artifact_only='true',
                       internal_image_only='true', internal_tests_only='true')
        with patch.dict(os.environ, GITHUB_RUN_ID=str(TEST_RUN)):
            self.assertEqual(internal.dispatch(request, True), (200, TEST_RUN))
        consumer = dict(request, internal_tests_only='false', internal_release_tests_run_id=str(TEST_RUN))
        self.assertEqual(internal.dispatch(consumer, False), (200, TEST_RUN))
        self.assertEqual(internal.dispatch(dict(consumer, verified_ui_run_ids='51611634706'), False), (200, TEST_RUN))
        with patch.dict(os.environ, GITHUB_RUN_ID=str(TEST_RUN)), self.assertRaises(ValueError):
            internal.dispatch(dict(request, verified_ui_run_ids='51611634706'), True)
        for change in (dict(internal_tests_only='true'), dict(internal_image_only='false'), dict(dry_run='false'),
                       dict(artifact_only='false'), dict(internal_release_tests_run_id='0'), dict(signed_build_run_id='5'),
                       dict(notary_progress_run_id='5'), dict(verified_pr_run_id='')):
            with self.subTest(change=change), self.assertRaises(ValueError):
                internal.dispatch(consumer | change, False)
        with self.assertRaises(ValueError):
            internal.dispatch(dict(request, internal_release_tests_run_id='22'), True)

    def test_reject_substituted_inputs_and_unverified_steps(self):
        for key in self.original:
            with self.subTest(key=key), patch.dict(self.original, {key: 'different'}), \
                    self.assertRaisesRegex(ValueError, 'does not match the run' if key == 'sourceSHA' else 'differ: ' + key):
                self.bind()
        with patch.dict(self.original, toolchain={'sdk': 'earlier'}), \
                self.assertRaisesRegex(ValueError, r'toolchain sdk \(earlier -> current\)$'):
            self.bind()
        for change in (dict(conclusion='failure'), dict(actor={'login': 'other'})):
            with patch.dict(self.run, change), self.assertRaises(ValueError):
                self.bind()
        for step in self.tester['steps']:
            with patch.dict(step, conclusion='skipped'), self.assertRaises(ValueError):
                self.bind()

    def test_the_signing_runner_must_have_the_toolchain_of_the_retained_tests(self):
        proof = self.bind()
        with patch.object(internal, 'toolchain', return_value={'sdk': 'current'}):
            internal.verify_toolchain(proof)
        with patch.object(internal, 'toolchain', return_value={'sdk': 'later'}), \
                self.assertRaisesRegex(ValueError, r'toolchain sdk \(current -> later\)$'):
            internal.verify_toolchain(proof)

    def test_reject_partial_or_replayed_suites(self):
        for change in (dict(scope='app'), dict(filter='only'), dict(sourceSHA=SOURCE), dict(serialAppTests=False),
                       dict(testExecutions=0), dict(phases=self.suite['phases'][1:]), dict(retainedBackends=[]),
                       dict(combinedFrameworks=dict(self.suite['combinedFrameworks'], completedRuns={'xctest': 2}))):
            with self.subTest(change=change), patch.dict(self.suite, change), self.assertRaises(ValueError):
                self.bind()

    def test_split_app_tests_need_complete_proof_from_every_process(self):
        def split():
            suite = copy.deepcopy(self.suite)
            def events(*ids, runs=1):
                return dict(startedFunctionIDs=list(ids), endedFunctionIDs=list(ids), skippedFunctionIDs=[], recordCount=len(ids),
                            functionExecutions=len(ids), runStarted=runs, runEnded=runs, discoveredFunctionIDs=list(ids),
                            emptySelection=False, skippedSelection=False)
            hosts = [dict(name=name, status='verified-execution', exitCode=0, pid=pid, command=['host', '--no-parallel'],
                          framework=dict(passed=True), originalHostReceipt=dict(
                              completed=True, abiSucceeded=True, pid=pid, sourceSHA=HEAD))
                     for pid, name in enumerate(('discovery', 'process-1', 'process-2'), 1)]
            hosts[1]['events'], hosts[2]['events'] = events('a'), events('b')
            suite['phases'][-1].update(discovery=hosts[0], processes=hosts[1:], events=events('a', 'b', runs=2))
            for key in ('startedRuns', 'completedRuns'):
                suite['combinedFrameworks'][key] = dict(xctest=2, swiftTesting=3)
            return suite, suite['phases'][-1]
        internal.verify_suite(split()[0], HEAD)
        for change in (lambda app: app['processes'].pop(),
                       lambda app: app['processes'].append(app['processes'][0]),
                       lambda app: app['discovery'].update(exitCode=1),
                       lambda app: app['processes'][0].update(exitCode=1),
                       lambda app: app['processes'][0].update(status='failed'),
                       lambda app: app['processes'][0].update(command=['host']),
                       lambda app: app['processes'][0]['framework'].update(passed=False),
                       lambda app: app['processes'][0]['originalHostReceipt'].update(sourceSHA=SOURCE),
                       lambda app: app['processes'][0].update(events=app['processes'][1]['events']),
                       lambda app: app['events']['discoveredFunctionIDs'].append('c')):
            suite, app = split()
            change(app)
            with self.assertRaises((ValueError, VerificationError)):
                internal.verify_suite(suite, HEAD)

    def test_seal_binds_gate_artifact_original_run_and_current_tree(self):
        proof = self.bind()
        gate = completed_job('release-gate', RUN, SOURCE, [
            'Bind exact PR source checks', 'Verify the original internal Release test run against the merged PR',
            'Retain the verified internal Release test binding'])
        jobs = [gate, job('release-tests', 3, conclusion='skipped')]
        env = dict(INTERNAL_TEST_PROOF='a' * 64, INTERNAL_PR_RUN='200', INTERNAL_TEST_RUN=str(TEST_RUN))
        run = dict(id=RUN, head_sha=SOURCE, head_branch=internal.BASE)
        files = ({'internal-tests.json': proof}, dict(sha256=env['INTERNAL_TEST_PROOF'], artifactID=8, jobID=19))
        with patch.object(internal, 'git', return_value=TREE) as git, patch.dict(os.environ, env), \
                patch.object(internal, 'acquire', side_effect=archived(itertools.repeat(files))):
            verified = internal.sealed_tests(run, jobs, IDENTITY)
            self.assertEqual(verified['origin']['runID'], TEST_RUN)
            self.assertEqual(verified['sourceSHA'], SOURCE)
            self.assertEqual(verified['suite']['sourceSHA'], HEAD)
            for key in env:
                with patch.dict(os.environ, {key: '99'}), self.assertRaises(ValueError):
                    internal.sealed_tests(run, jobs, IDENTITY)
            for key in IDENTITY:
                with self.assertRaises(ValueError):
                    internal.sealed_tests(run, jobs, dict(IDENTITY, **{key: 'different'}))
            git.return_value = 'f' * 40
            with self.assertRaises(ValueError):
                internal.sealed_tests(run, jobs, IDENTITY)
