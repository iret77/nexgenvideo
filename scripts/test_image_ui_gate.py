import io
import json
import tempfile
import unittest
import zipfile

import image_ui_gate as gate
import product_fingerprint
from test_product_fingerprint import DRIVER, Repository

SECTIONS = ('planning.script-100', 'frames.sketches-100', 'performance-100')
DIGEST = 'sha256:' + '0' * 64


class FakeGitHub:
    """Serves runs and their qualification artifacts the way the Actions API returns them."""

    def __init__(self):
        self.runs, self.files, self.job_lists = {}, {}, {}

    def add(self, run_id, head, rows, number, *, attempt=1, recorded=None, identity=None, artifact_attempt=None,
            jobs=None, requalification=None, **run_fields):
        self.runs[run_id] = dict({'id': run_id, 'repository': {'full_name': gate.REPOSITORY}, 'path': gate.WORKFLOW,
                                  'event': 'workflow_dispatch', 'status': 'completed', 'head_sha': head,
                                  'run_attempt': attempt, 'run_number': number}, **run_fields)
        if isinstance(rows, dict):
            rows = [{'id': name, 'case': name.split('.')[0].rsplit('-', 1)[0], 'scale': 1.0, 'completed': passed}
                    for name, passed in rows.items()]
        summary = {'schema': 'nexgenvideo/native-summary/1', 'completed': all(row['completed'] for row in rows),
                   'identity': identity or {'schema': 'nexgenvideo/native-input/1', 'sourceSHA': head,
                                            'runtimeRunID': run_id, 'runtimeArtifactName': gate.RUNTIME_ARTIFACT,
                                            'runtimeArtifactID': run_id * 10 + 1, 'runtimeArtifactDigest': DIGEST,
                                            'runtimeReceiptsArtifactID': run_id * 10 + 2,
                                            'runtimeReceiptsArtifactDigest': DIGEST},
                   'results': rows, 'errors': []}
        if requalification is not None:
            summary['requalification'] = requalification
        self.files[run_id] = (artifact_attempt or attempt, summary, recorded)
        self.job_lists[run_id] = jobs if jobs is not None else [
            {'name': 'build', 'conclusion': 'success', 'status': 'completed', 'run_attempt': 1, 'head_sha': head},
            {'name': 'qualification', 'conclusion': 'success', 'status': 'completed', 'run_attempt': attempt,
             'head_sha': head}]

    def jobs(self, run_id):
        return self.job_lists[run_id]

    def run(self, run_id):
        return self.runs[run_id]

    def artifacts(self, run_id):
        attempt = self.files[run_id][0]
        run = self.runs[run_id]
        origin = {'id': run_id, 'head_sha': run['head_sha']}
        return [{'id': run_id * 10, 'name': f'native-qualification-a{attempt}', 'expired': False,
                 'digest': DIGEST, 'workflow_run': origin},
                {'id': run_id * 10 + 1, 'name': gate.RUNTIME_ARTIFACT, 'expired': True, 'digest': DIGEST,
                 'workflow_run': origin},
                {'id': run_id * 10 + 2, 'name': 'workspace-ui-receipts', 'expired': False, 'digest': DIGEST,
                 'workflow_run': origin}]

    def download(self, artifact, archive):
        run_id = artifact['id'] // 10
        _, summary, recorded = self.files[run_id]
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, 'w') as bundle:
            bundle.writestr('result.json', json.dumps(summary))
            bundle.writestr('product-fingerprint.json', json.dumps(recorded))
        archive.write_bytes(buffer.getvalue())


class ImageGateTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.repository = Repository(self.directory.name)
        self.first = self.repository.head()
        self.github = FakeGitHub()

    def tearDown(self):
        self.directory.cleanup()

    def record(self, commit):
        return product_fingerprint.record(commit, self.repository.root)

    def add(self, run_id, head, rows, number=None, **fields):
        fields.setdefault('recorded', self.record(head))
        self.github.add(run_id, head, rows, number or run_id, **fields)

    def evaluate(self, runs, candidate=None):
        return gate.evaluate(runs, candidate or self.repository.head(), self.github, self.repository.root, SECTIONS)

    def test_a_running_run_does_not_hide_what_completed_runs_already_decide(self):
        self.add(1, self.first, dict(dict.fromkeys(SECTIONS, True), **{'frames.sketches-100': False}))
        self.add(3, self.first, {'frames.sketches-100': False})
        for pending, faulty in ((4, False), (2, True)):
            with self.subTest(pending=pending):
                self.add(pending, self.first, {}, status='in_progress')
                faults = gate.settled_faults([1, 3, pending], [pending], self.first, self.github, self.repository.root, SECTIONS)
                self.assertEqual(any('frames.sketches-100' in line for line in faults), faulty, faults)
        self.github.runs[3]['repository'] = {'full_name': 'someone/else'}
        self.assertTrue(gate.settled_faults([3, 4], [4], self.first, self.github, self.repository.root, SECTIONS))

    def states(self, report):
        return {item['section']: item['state'] for item in report['sections']}

    def test_green_evidence_for_every_section_is_accepted(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True))
        report = self.evaluate([1])
        self.assertTrue(report['accepted'], gate.describe(report))
        self.assertEqual(set(self.states(report).values()), {'green'})

    def test_a_missing_section_is_named(self):
        self.add(1, self.first, {'planning.script-100': True, 'frames.sketches-100': True})
        report = self.evaluate([1])
        self.assertFalse(report['accepted'])
        self.assertEqual(self.states(report)['performance-100'], 'missing')
        self.assertIn('performance-100: no named run holds a result.', gate.describe(report))

    def test_a_red_section_is_named(self):
        self.add(1, self.first, dict(dict.fromkeys(SECTIONS, True), **{'frames.sketches-100': False}))
        report = self.evaluate([1])
        self.assertFalse(report['accepted'])
        self.assertEqual(self.states(report), {'planning.script-100': 'green', 'frames.sketches-100': 'red',
                                               'performance-100': 'green'})

    def test_a_newer_red_run_overrides_an_older_green_one(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True))
        self.add(2, self.first, {'frames.sketches-100': False})
        report = self.evaluate([1, 2])
        self.assertFalse(report['accepted'])
        self.assertEqual(self.states(report)['frames.sketches-100'], 'red')
        self.assertEqual(report['sections'][1]['runID'], 2)

    def test_a_newer_green_rerun_of_only_the_red_sections_completes_the_evidence(self):
        self.add(1, self.first, dict(dict.fromkeys(SECTIONS, True), **{'frames.sketches-100': False}))
        fix = self.repository.write({DRIVER: 'enum PlanningFlowAcceptance { static let fixed = 2 }\n'}, 'harness fix')
        self.add(2, fix, {'frames.sketches-100': True})
        report = self.evaluate([2, 1])
        self.assertTrue(report['accepted'], gate.describe(report))
        self.assertEqual([item['runID'] for item in report['sections']], [1, 2, 1])

    def test_a_later_rerun_of_an_older_run_does_not_override_a_newer_run(self):
        self.add(5, self.first, {'frames.sketches-100': False})
        self.add(4, self.first, dict.fromkeys(SECTIONS, True), attempt=3)
        report = self.evaluate([4, 5])
        self.assertEqual(self.states(report)['frames.sketches-100'], 'red')

    def test_a_run_without_its_own_successful_build_is_refused(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True), jobs=[
            {'name': 'build', 'conclusion': 'skipped', 'status': 'completed', 'run_attempt': 1, 'head_sha': self.first},
            {'name': 'qualification', 'conclusion': 'success', 'status': 'completed', 'run_attempt': 1,
             'head_sha': self.first}])
        report = self.evaluate([1])
        self.assertFalse(report['accepted'])
        self.assertIn('build job', report['refusedRuns'][0]['reason'])

    def test_a_runtime_from_another_run_is_refused(self):
        identity = {'schema': 'nexgenvideo/native-input/1', 'sourceSHA': self.first, 'runtimeRunID': 1,
                    'runtimeArtifactName': gate.RUNTIME_ARTIFACT, 'runtimeArtifactID': 991, 'runtimeArtifactDigest': DIGEST,
                    'runtimeReceiptsArtifactID': 12, 'runtimeReceiptsArtifactDigest': DIGEST}
        self.add(1, self.first, dict.fromkeys(SECTIONS, True), identity=identity)
        report = self.evaluate([1])
        self.assertFalse(report['accepted'])
        self.assertIn('artifact this run built', report['refusedRuns'][0]['reason'])

    def test_an_expired_app_archive_still_binds_through_the_build_receipts(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True))
        listed = self.github.artifacts
        self.github.artifacts = lambda run_id: [item for item in listed(run_id) if item['name'] != gate.RUNTIME_ARTIFACT]
        self.assertTrue(self.evaluate([1])['accepted'])
        self.github.artifacts = lambda run_id: [item for item in listed(run_id) if item['name'] != 'workspace-ui-receipts']
        self.assertFalse(self.evaluate([1])['accepted'])

    def test_a_row_whose_id_disagrees_with_its_case_or_scale_is_refused(self):
        for row in ({'id': 'frames.sketches-100', 'case': 'planning', 'scale': 1.0},
                    {'id': 'frames.sketches-100', 'case': 'frames', 'scale': 1.5},
                    {'case': 'frames', 'scale': 1.004}, {'case': 'frames.sketches', 'scale': 1.0}):
            with self.subTest(row=row):
                self.github = FakeGitHub()
                rows = [dict(row, completed=True)] + [{'id': name, 'case': name.split('.')[0].rsplit('-', 1)[0],
                                                       'scale': 1.0, 'completed': True} for name in SECTIONS[:1]]
                self.add(1, self.first, rows)
                report = self.evaluate([1])
                self.assertFalse(report['accepted'])
                self.assertNotEqual(self.states(report)['frames.sketches-100'], 'green')

    def test_an_integer_scale_still_names_its_section(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True))
        self.add(2, self.first, [{'case': 'performance', 'scale': 1, 'completed': False}])
        self.assertEqual(self.states(self.evaluate([1, 2]))['performance-100'], 'red')

    def test_the_generation_batch_row_is_no_section(self):
        rows = [{'id': name, 'case': name.split('.')[0].rsplit('-', 1)[0], 'scale': 1.0, 'completed': True}
                for name in SECTIONS] + [{'case': 'generationbatch', 'scale': 0, 'completed': False}]
        self.add(1, self.first, rows)
        self.assertTrue(self.evaluate([1])['accepted'])

    def test_evidence_on_other_product_sources_is_refused(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True))
        candidate = self.repository.write({'Sources/NexGenVideo/App/main.swift': 'print(3)\n'}, 'product change')
        report = self.evaluate([1], candidate)
        self.assertFalse(report['accepted'])
        self.assertEqual(set(self.states(report).values()), {'mismatch'})

    def test_a_reviewed_scope_carries_only_the_sections_no_changed_path_reaches(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True))
        candidate = self.repository.write({'Sources/NexGenVideo/App/main.swift': 'print(3)\n',
                                           'Sources/NexGenVideo/Frames.swift': 'let frames = 1\n'}, 'product change')
        scopes = [{'paths': ['Sources/NexGenVideo/App/main.swift'], 'sections': []},
                  {'paths': ['Sources/NexGenVideo/Frames*'], 'sections': ['frames.*']}]
        first, last = (gate.product_fingerprint.fingerprint(commit, self.repository.root) for commit in (self.first, candidate))
        def judge(scopes, runs=(1,), pair=(first, last)):
            return gate.evaluate(runs, candidate, self.github, self.repository.root, SECTIONS,
                                 {'from': [pair[0]], 'to': pair[1], 'scopes': scopes})
        report = judge(scopes)
        self.assertFalse(report['accepted'])
        self.assertEqual(self.states(report), {'planning.script-100': 'carried', 'frames.sketches-100': 'mismatch',
                                               'performance-100': 'carried'})
        self.assertEqual(set(self.states(judge(scopes[:1])).values()), {'mismatch'})
        for pair in ((first, 'b' * 64), ('b' * 64, last), ('', '')):
            self.assertEqual(set(self.states(judge(scopes, pair=pair)).values()), {'mismatch'})
        self.add(2, candidate, {'frames.sketches-100': True})
        self.assertTrue(judge(scopes, (1, 2))['accepted'])
        self.add(3, self.first, {'planning.script-100': False})
        self.assertEqual(self.states(judge(scopes, (1, 2, 3)))['planning.script-100'], 'red')

    def test_each_listed_earlier_product_is_judged_by_its_own_changes(self):
        frames, pack = 'Sources/NexGenVideo/Frames.swift', 'Sources/NexGenVideo/Pack.swift'
        self.add(1, self.first, dict.fromkeys(SECTIONS, True))
        second = self.repository.write({frames: 'let frames = 1\n'}, 'frames change')
        self.add(2, second, {'frames.sketches-100': True})
        candidate = self.repository.write({pack: 'let version = 2\n'}, 'version change')
        first, middle, last = (gate.product_fingerprint.fingerprint(commit, self.repository.root)
                               for commit in (self.first, second, candidate))
        scopes = [{'paths': [frames], 'sections': ['frames.*']}, {'paths': [pack], 'sections': []}]
        def judge(origins, runs=(1, 2)):
            return gate.evaluate(runs, candidate, self.github, self.repository.root, SECTIONS,
                                 {'from': origins, 'to': last, 'scopes': scopes})
        self.assertTrue(judge([first, middle])['accepted'])
        self.assertEqual(self.states(judge([first, middle], (1,)))['frames.sketches-100'], 'mismatch')
        self.assertEqual(self.states(judge([first]))['frames.sketches-100'], 'mismatch')
        self.assertEqual(self.states(judge([middle]))['planning.script-100'], 'mismatch')

    def test_a_malformed_scope_is_refused(self):
        path = self.repository.root / 'scope.json'
        def load(paths, sections, **changes):
            path.write_text(json.dumps({'schema': 'nexgenvideo/ui-section-scope/2', 'from': ['a' * 64], 'to': 'b' * 64,
                                        'scopes': [{'paths': paths, 'sections': sections}], **changes}))
            return gate.load_scopes(path, SECTIONS)
        self.assertEqual(load(['Sources/*'], ['frames.*'])['scopes'], [{'paths': ['Sources/*'], 'sections': ['frames.*']}])
        for paths, sections, changes in (([], [], {}), ('Sources/*', [], {}), (['Sources/*'], 'frames.sketches-100', {}),
                                         (['Sources/*'], ['film.*'], {}), (['Sources/*'], [], {'to': None}),
                                         (['Sources/*'], [], {'from': []}), (['Sources/*'], [], {'from': 'a' * 64}),
                                         (['Sources/*'], [], {'fingerprint': 'a' * 64})):
            with self.subTest(paths=paths, sections=sections, changes=changes), self.assertRaises(ValueError):
                load(paths, sections, **changes)

    def test_the_repository_scope_is_valid(self):
        gate.load_scopes()

    def test_an_acceptance_only_difference_keeps_green_sections_valid(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True))
        candidate = self.repository.write({DRIVER: 'enum PlanningFlowAcceptance { static let fixed = 3 }\n',
                                           'scripts/workspace_ui_acceptance.py': 'CASES = ("frames",)\n'}, 'harness')
        report = self.evaluate([1], candidate)
        self.assertTrue(report['accepted'], gate.describe(report))

    def test_a_recorded_fingerprint_that_git_does_not_reproduce_is_refused(self):
        forged = dict(self.record(self.first), fingerprint='f' * 64)
        self.add(1, self.first, dict.fromkeys(SECTIONS, True), recorded=forged)
        report = self.evaluate([1])
        self.assertFalse(report['accepted'])
        self.assertIn('recomputed from git', report['refusedRuns'][0]['reason'])

    def merge_side_branch(self):
        self.repository.git('checkout', '-q', '-b', 'side')
        intermediate = self.repository.write({'docs/notes.md': 'side\n'}, 'side 1')
        head = self.repository.write({'docs/notes.md': 'side 2\n'}, 'side 2')
        self.repository.git('checkout', '-q', 'main')
        self.repository.write({'docs/other.md': 'main\n'}, 'main')
        self.repository.git('-c', 'core.editor=true', 'merge', '-q', '--no-ff', '-m', 'merge side', 'side')
        return intermediate, head

    def test_an_intermediate_pull_request_commit_is_refused(self):
        intermediate, _ = self.merge_side_branch()
        self.add(1, intermediate, dict.fromkeys(SECTIONS, True))
        report = self.evaluate([1])
        self.assertFalse(report['accepted'])
        self.assertIn('first-parent', report['refusedRuns'][0]['reason'])

    def test_the_exact_head_of_a_merged_pull_request_counts(self):
        _, head = self.merge_side_branch()
        self.add(1, head, dict.fromkeys(SECTIONS, True))
        self.assertTrue(self.evaluate([1])['accepted'])

    def requalify(self, run_id, origin, head, rows, **fields):
        source = self.github.runs[origin]
        identity = self.github.files[origin][1]['identity']
        fields.setdefault('requalification', {'schema': gate.REQUALIFICATION_SCHEMA, 'originRunID': origin,
                                              'originAttempt': 1, 'originCommit': source['head_sha'],
                                              'validatorCommit': head})
        fields.setdefault('jobs', [{'name': 'requalification', 'conclusion': 'success', 'status': 'completed',
                                    'run_attempt': 1, 'head_sha': head}])
        self.add(run_id, head, rows, identity=identity, recorded=self.record(source['head_sha']), **fields)

    def test_a_requalification_turns_a_section_green_on_the_origin_product(self):
        self.add(1, self.first, dict(dict.fromkeys(SECTIONS, True), **{'frames.sketches-100': False}))
        validators = self.repository.write({'scripts/workspace_ui_acceptance.py': 'CASES = ("fixed",)\n'}, 'validators')
        self.requalify(2, 1, validators, {'frames.sketches-100': True})
        report = self.evaluate([1, 2])
        self.assertTrue(report['accepted'], gate.describe(report))
        decided = report['sections'][1]
        self.assertEqual(decided['runID'], 2)
        run = next(item for item in report['runs'] if item['runID'] == 2)
        self.assertEqual((run['commit'], run['validatorCommit'], run['originRunID']), (self.first, validators, 1))

    def test_a_requalification_after_a_product_change_is_refused(self):
        self.add(1, self.first, {'frames.sketches-100': False})
        changed = self.repository.write({'Sources/NexGenVideo/App/main.swift': 'print(4)\n'}, 'product')
        self.requalify(2, 1, changed, {'frames.sketches-100': True})
        report = self.evaluate([2])
        self.assertFalse(report['accepted'])
        self.assertIn('product changed', report['refusedRuns'][0]['reason'])

    def test_a_requalification_of_an_unreviewed_or_supplied_origin_is_refused(self):
        intermediate, _ = self.merge_side_branch()
        self.add(1, intermediate, {'frames.sketches-100': False})
        self.requalify(2, 1, self.repository.head(), {'frames.sketches-100': True})
        report = self.evaluate([2])
        self.assertFalse(report['accepted'])
        self.assertIn('origin run 1 does not count', report['refusedRuns'][0]['reason'])
        self.github = FakeGitHub()
        self.add(3, self.first, {'frames.sketches-100': False}, jobs=[
            {'name': 'build', 'conclusion': 'skipped', 'status': 'completed', 'run_attempt': 1, 'head_sha': self.first}])
        self.requalify(4, 3, self.repository.head(), {'frames.sketches-100': True})
        self.assertIn('build job', self.evaluate([4])['refusedRuns'][0]['reason'])

    def test_a_requalification_record_naming_itself_or_another_validator_is_refused(self):
        self.add(1, self.first, {'frames.sketches-100': False})
        head = self.repository.head()
        for record in ({'schema': gate.REQUALIFICATION_SCHEMA, 'originRunID': 2, 'originCommit': self.first,
                        'validatorCommit': head},
                       {'schema': gate.REQUALIFICATION_SCHEMA, 'originRunID': 1, 'originCommit': self.first,
                        'validatorCommit': self.first[:-1] + '0'}):
            with self.subTest(record=record):
                self.requalify(2, 1, head, {'frames.sketches-100': True}, requalification=record)
                self.assertFalse(self.evaluate([2])['accepted'])

    def test_a_requalification_of_an_origin_that_ran_again_is_refused(self):
        self.add(1, self.first, {'frames.sketches-100': False}, attempt=2)
        self.requalify(2, 1, self.first, {'frames.sketches-100': True})
        self.assertIn('ran again', self.evaluate([2])['refusedRuns'][0]['reason'])

    def test_expired_build_receipts_are_refused(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True))
        listed = self.github.artifacts
        self.github.artifacts = lambda run_id: [dict(item, expired=True) if item['name'] == 'workspace-ui-receipts' else item
                                                for item in listed(run_id)]
        self.assertFalse(self.evaluate([1])['accepted'])

    def test_a_skipped_qualification_job_is_refused(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True), jobs=[
            {'name': 'build', 'conclusion': 'success', 'status': 'completed', 'run_attempt': 1, 'head_sha': self.first},
            {'name': 'qualification', 'conclusion': 'skipped', 'status': 'completed', 'run_attempt': 1,
             'head_sha': self.first}])
        self.assertFalse(self.evaluate([1])['accepted'])

    def test_only_the_second_parent_of_a_merge_counts_as_a_pull_request_head(self):
        heads = []
        for name in ('one', 'two'):
            self.repository.git('checkout', '-q', '-b', name, self.first)
            heads.append(self.repository.write({f'docs/{name}.md': name + '\n'}, name))
        self.repository.git('checkout', '-q', 'main')
        self.repository.git('-c', 'core.editor=true', 'merge', '-q', '--no-ff', '-m', 'octopus', 'one', 'two')
        states = gate.merged_states(self.repository.head(), self.repository.root)
        self.assertNotIn(heads[0], states)
        self.assertNotIn(heads[1], states)

    def test_a_requalification_needs_its_completed_job(self):
        self.add(1, self.first, {'frames.sketches-100': False})
        self.requalify(2, 1, self.first, {'frames.sketches-100': True}, jobs=[
            {'name': 'qualification', 'conclusion': 'success', 'status': 'completed', 'run_attempt': 1,
             'head_sha': self.first}])
        self.assertIn('requalification job', self.evaluate([2])['refusedRuns'][0]['reason'])

    def test_a_run_that_tested_a_supplied_app_is_refused(self):
        identity = {'schema': 'nexgenvideo/native-input/2', 'sourceSHA': self.first, 'runtimeRunID': 99,
                    'runtimeArtifactName': gate.RUNTIME_ARTIFACT, 'retainedRelease': {}}
        self.add(1, self.first, dict.fromkeys(SECTIONS, True), identity=identity)
        report = self.evaluate([1])
        self.assertFalse(report['accepted'])
        self.assertIn('supplied app', report['refusedRuns'][0]['reason'])

    def test_a_run_of_another_workflow_is_refused(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True), path='.github/workflows/ci-batch.yml')
        self.assertFalse(self.evaluate([1])['accepted'])

    def test_the_latest_attempt_must_hold_its_own_qualification(self):
        self.add(1, self.first, dict.fromkeys(SECTIONS, True), attempt=2, artifact_attempt=1)
        report = self.evaluate([1])
        self.assertFalse(report['accepted'])
        self.assertIn('latest attempt 2', report['refusedRuns'][0]['reason'])

    def test_a_running_run_on_the_same_product_may_start_the_image_but_never_seals_it(self):
        self.github.add(7, self.first, {}, 7, status='in_progress', jobs=[
            {'name': 'Native lane 1', 'conclusion': None, 'run_attempt': 1}])
        self.assertEqual(gate.running([7], self.first, self.github, self.repository.root), [7])
        self.assertFalse(gate.evaluate([7], self.first, self.github, self.repository.root, SECTIONS)['accepted'])
        self.github.job_lists[7][0]['conclusion'] = 'failure'
        with self.assertRaisesRegex(ValueError, 'already has a failed job'):
            gate.running([7], self.first, self.github, self.repository.root)
        self.github.add(8, 'f' * 40, {}, 8, status='in_progress', jobs=[])
        with self.assertRaisesRegex(ValueError, 'does not test the product sources'):
            gate.running([8], self.first, self.github, self.repository.root)
        candidate = self.repository.write({'Sources/NexGenVideo/App/main.swift': 'print(3)\n'}, 'product change')
        first, last = (gate.product_fingerprint.fingerprint(commit, self.repository.root) for commit in (self.first, candidate))
        self.github.job_lists[7][0]['conclusion'] = None
        for pair, accepted in (((first, last), True), ((first, 'b' * 64), False), (('b' * 64, last), False)):
            review = {'from': ['c' * 64, pair[0]], 'to': pair[1], 'scopes': []}
            with self.subTest(pair=pair):
                if accepted:
                    self.assertEqual(gate.running([7], candidate, self.github, self.repository.root, review), [7])
                else:
                    with self.assertRaisesRegex(ValueError, 'does not test the product sources'):
                        gate.running([7], candidate, self.github, self.repository.root, review)
        self.add(9, self.first, dict.fromkeys(SECTIONS, True), path='.github/workflows/ci-batch.yml')
        with self.assertRaisesRegex(ValueError, 'not a dispatched Workspace UI Acceptance run'):
            gate.running([9], self.first, self.github, self.repository.root)

    def test_the_seal_waits_for_running_runs_and_gives_up_after_its_limit(self):
        self.github.add(7, self.first, {}, 7, status='in_progress')
        naps = []
        def finish(seconds):
            naps.append(seconds)
            self.github.runs[7]['status'] = 'completed'
        gate.wait_for([7], 1, self.github, finish)
        self.assertEqual(naps, [30])
        self.github.runs[7]['status'] = 'in_progress'
        with self.assertRaisesRegex(ValueError, 'did not complete within 1 minutes'):
            gate.wait_for([7], 1, self.github, lambda seconds: None)

    def test_run_ids_are_validated(self):
        self.assertEqual(gate.parse_runs('51611634706, 51394702681'), [51611634706, 51394702681])
        for value in ('', 'abc', '1,1', '0'):
            with self.subTest(value=value), self.assertRaises(ValueError):
                gate.parse_runs(value)

    def test_rows_without_section_ids_use_case_and_scale(self):
        self.assertEqual(gate.row_id({'case': 'planning', 'scale': 1.0}), 'planning-100')
        self.assertEqual(gate.row_id({'case': 'planning', 'scale': 1.25}), 'planning-125')
        self.assertEqual(gate.row_id({'id': 'planning.script-100', 'case': 'planning', 'scale': 1.0}),
                         'planning.script-100')

    def test_required_sections_cover_the_five_flows_at_100(self):
        class Module:
            pass
        module = Module()
        self.assertEqual(gate.required_sections(module), ('planning-100', 'frames-100', 'filmreview-100',
                                                          'corefilmreview-100', 'performance-100'))
        module.IMAGE_GATE_SECTIONS = ('planning.script-100', 'planning.bible-100', 'frames.sketches-100',
                                      'filmreview.review-100', 'corefilmreview.review-100', 'performance.roles-100')
        self.assertEqual(len(gate.required_sections(module)), 6)
        for sections in (('planning.script-100', 'frames.sketches-100', 'filmreview.review-100',
                          'corefilmreview.review-100'),
                         module.IMAGE_GATE_SECTIONS + ('frames.sketches-150',),
                         module.IMAGE_GATE_SECTIONS + ('planning.script-100',), ()):
            module.IMAGE_GATE_SECTIONS = sections
            with self.subTest(sections=sections), self.assertRaises(ValueError):
                gate.required_sections(module)

    def test_the_repository_list_is_valid(self):
        self.assertTrue(gate.required_sections())

if __name__ == '__main__':
    unittest.main()
