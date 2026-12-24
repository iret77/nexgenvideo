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
            jobs=None, **run_fields):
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
                {'id': run_id * 10 + 2, 'name': 'workspace-ui-receipts', 'expired': True, 'digest': DIGEST,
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

    def test_a_run_off_the_first_parent_history_is_refused(self):
        self.repository.git('checkout', '-q', '-b', 'side')
        side = self.repository.write({'docs/notes.md': 'side\n'}, 'side')
        self.repository.git('checkout', '-q', 'main')
        self.repository.write({'docs/other.md': 'main\n'}, 'main')
        self.repository.git('-c', 'core.editor=true', 'merge', '-q', '--no-ff', '-m', 'merge side', 'side')
        self.add(1, side, dict.fromkeys(SECTIONS, True))
        report = self.evaluate([1])
        self.assertFalse(report['accepted'])
        self.assertIn('first-parent', report['refusedRuns'][0]['reason'])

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
