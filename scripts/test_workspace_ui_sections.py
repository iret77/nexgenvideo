"""Sections of migrated owner flows: selection, lanes and one result row per section."""
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import image_ui_gate as gate
import workspace_native_ci as ci
import workspace_ui_acceptance as acceptance
from workspace_ui_sections import IMAGE_GATE_CASES, SECTIONS, entries, parse

CORE = SECTIONS['corefilmreview']


class SectionSelectionTests(unittest.TestCase):
    def test_a_migrated_case_runs_only_as_its_sections(self):
        plan = ci.selection('all', 'corefilmreview')
        self.assertEqual([row['id'] for row in plan['matrix']['include']],
                         [f'corefilmreview.{name}-{scale}' for scale in ('100', '150') for name in CORE])
        self.assertTrue(all(row['section'] in CORE for row in plan['matrix']['include']))
        whole = ci.selection('all', 'corefilmreview-100')['matrix']['include']
        self.assertEqual([row['id'] for row in whole], [f'corefilmreview.{name}-100' for name in CORE])
        single = ci.selection('all', 'corefilmreview.take-100,mediabrowser-100')['matrix']['include']
        self.assertEqual(single, [{'id': 'corefilmreview.take-100', 'case': 'corefilmreview', 'section': 'take', 'scale': 1.0},
                                  {'id': 'mediabrowser-100', 'case': 'mediabrowser', 'scale': 1.0}])

    def test_unknown_repeated_or_foreign_sections_are_refused(self):
        for selected in ('corefilmreview.unknown-100', 'corefilmreview.take-125', 'planning.take-100',
                         'corefilmreview.take-100,corefilmreview-100', 'corefilmreview.take-100,corefilmreview.take-100'):
            with self.subTest(selected=selected), self.assertRaises(ValueError):
                ci.selection('all', selected)
        self.assertIsNone(parse('planning.take-100'))
        self.assertEqual(parse('corefilmreview.take-150'), ('corefilmreview', 'take', '150'))

    def test_the_lanes_distribute_sections_and_bound_each_by_the_section_limit(self):
        plan = ci.native_plan('all', 'corefilmreview-100')
        placed = [row['id'] for lane in plan['lanes'] for row in lane['entries']]
        self.assertEqual(sorted(placed), sorted(f'corefilmreview.{name}-100' for name in CORE))
        self.assertEqual(len(plan['lanes']), ci.LANES)
        from workspace_native_case import SECTION_TIMEOUT_SECONDS
        self.assertEqual(ci.inner_limit('corefilmreview', 'take'), SECTION_TIMEOUT_SECONDS + ci.TEARDOWN_SECONDS)
        self.assertLess(ci.inner_limit('corefilmreview', 'take'), ci.inner_limit('corefilmreview'))

    def test_the_image_gate_lists_the_sections_of_migrated_cases_and_the_whole_others(self):
        expected = tuple(row['id'] for case in IMAGE_GATE_CASES for row in entries(case, 1.0))
        self.assertEqual(acceptance.IMAGE_GATE_SECTIONS, expected)
        self.assertIn('frames-100', expected)
        self.assertNotIn('corefilmreview-100', expected)
        self.assertNotIn('planning-100', expected)
        self.assertEqual([name for name in expected if name.startswith('planning.')],
                         [f'planning.{name}-100' for name in ('documents', 'script', 'storyboard', 'board')])
        self.assertTrue({f'corefilmreview.{name}-100' for name in CORE} <= set(expected))
        self.assertEqual(gate.required_sections(acceptance), expected)

    def test_the_section_reaches_the_app_and_its_dialog_scenario(self):
        driver = (ci.ROOT / 'scripts/workspace_native_case.py').read_text()
        self.assertIn("environment['NGV_WORKSPACE_UI_SECTION'] = section", driver)
        self.assertIn("scenario = case + '.' + section", driver)
        dialogs = (ci.ROOT / 'scripts/file-dialog-ui/Tests/FileDialogTests.swift').read_text()
        for name in CORE:
            self.assertIn(f'"{name}"', dialogs)

    def test_every_source_flow_saves_its_film_in_the_dialog_helper(self):
        dialogs = (ci.ROOT / 'scripts/file-dialog-ui/Tests/FileDialogTests.swift').read_text()
        for case in ('"animatedstill", "framecontinuation", "nativeextension"', '"aienhanced"'):
            with self.subTest(case=case):
                steps = dialogs.split(f'case {case}:', 1)[1].split('case "', 1)[0].rsplit('return [', 1)[1]
                self.assertTrue(steps.strip().endswith('.save(directory.appendingPathComponent("owner-v2-film.mp4"))]'))


class SectionResultTests(unittest.TestCase):
    """Two deliberately broken sections are reported in the same result while every other section ran and passed."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.environment = patch.dict(os.environ, {'GITHUB_RUN_ID': '77', 'GITHUB_RUN_ATTEMPT': '1',
                                                   'RUNNER_TEMP': str(self.root)})
        self.environment.start()
        self.plan = ci.native_plan('all', 'corefilmreview-100')
        self.plan_file = self.root / 'plan.json'; self.plan_file.write_text(json.dumps(self.plan))
        self.identity = {'sourceSHA': 'a' * 40, 'archiveSHA256': 'b' * 64, 'planSHA256': ci.sha(self.plan_file)}
        self.identity_file = self.root / 'identity.json'; self.identity_file.write_text(json.dumps(self.identity))

    def tearDown(self):
        self.environment.stop(); self.temp.cleanup()

    def run_lanes(self, broken):
        def entry(row, executable, identity_file, root, publication, bible_python, cache, roots):
            evidence = root / row['id']; evidence.mkdir(parents=True)
            completed = row['section'] not in broken
            (evidence / 'case-result.json').write_text(json.dumps({'schema': 'nexgenvideo/native-case/1', 'case': row['case'],
                'section': row['section'], 'scale': row['scale'], 'identity': self.identity, 'completed': completed,
                'exitCode': 0 if completed else 2}))
            ci.archive_evidence(evidence, identity_file, row['case'], float(row['scale']), publication / row['id'], section=row['section'])
            return {'id': row['id'], 'case': row['case'], 'section': row['section'], 'scale': row['scale'],
                    'exitCode': 0 if completed else 1, 'elapsedSeconds': 1.0, 'leftoverProcesses': [],
                    'manifestSHA256': ci.sha(publication / row['id'] / 'evidence-manifest.json')}
        artifacts = self.root / 'artifacts'
        codes = []
        with patch.object(ci, 'run_entry', side_effect=entry):
            for lane in self.plan['lanes']:
                listed = ','.join(row['id'] for row in lane['entries'])
                codes.append(ci.run_lane(self.plan_file, self.identity_file, ci.sha(self.identity_file), lane['lane'], listed,
                    self.root / 'app/Contents/MacOS/NexGenVideo', self.root / f'lane-{lane["lane"]}',
                    artifacts / f'native-lane-{lane["lane"]}-a1'))
        return artifacts, codes

    def summarize(self, artifacts):
        def verify(record, root, identity, case, scale, section=None):
            return record.get('section') == section and record.get('completed') is True and record.get('exitCode') == 0
        with patch.object(ci, 'verify_result', side_effect=verify):
            code = ci.summarize(artifacts, self.root / 'summary', self.plan_file, self.identity_file, ci.sha(self.identity_file))
        return code, json.loads((self.root / 'summary/result.json').read_text())

    def test_two_broken_sections_fail_alone_and_the_others_still_run(self):
        artifacts, codes = self.run_lanes({'references', 'film'})
        lanes = [json.loads((artifacts / f'native-lane-{lane["lane"]}-a1/lane-result.json').read_text()) for lane in self.plan['lanes']]
        self.assertEqual(sorted(row['id'] for lane in lanes for row in lane['entries']),
                         sorted(f'corefilmreview.{name}-100' for name in CORE))
        self.assertIn(1, codes)
        code, report = self.summarize(artifacts)
        self.assertEqual(code, 1)
        self.assertFalse(report['completed'])
        rows = {row['id']: row for row in report['results']}
        self.assertEqual(set(rows), {f'corefilmreview.{name}-100' for name in CORE})
        self.assertEqual({row['section'] for row in rows.values() if not row['completed']}, {'references', 'film'})
        self.assertTrue(all(row['completed'] for row in rows.values() if row['section'] not in {'references', 'film'}))
        self.assertTrue(all(row['case'] == 'corefilmreview' and row['scale'] == 1.0 for row in rows.values()))

    def test_all_sections_green_complete_the_case(self):
        artifacts, codes = self.run_lanes(set())
        self.assertEqual(codes, [0] * len(self.plan['lanes']))
        code, report = self.summarize(artifacts)
        self.assertEqual(code, 0)
        self.assertTrue(report['completed'])
        self.assertEqual(len(report['results']), len(CORE))


if __name__ == '__main__':
    unittest.main()
