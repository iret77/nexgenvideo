import copy
import os
import subprocess
import unittest
from unittest.mock import patch

import internal_release_tests as internal
import internal_test_selection as selection


class InternalTestSelectionTests(unittest.TestCase):
    def setUp(self):
        self.inventory = {
            'xctest': dict(passed=['App.UndoTests testUndo'], skipped=[]),
            'engine-swift-testing': dict(passed=['Engine.FrameTests/id()/Frame.swift:2:6',
                                                 'Engine.RenderTests/source()/Render.swift:3:6'], skipped=[]),
            'app-swift-testing': dict(passed=['App.SidebarTests/show()/Sidebar.swift:5:6'],
                                      skipped=['App.OptionalTests/skip()/Optional.swift:2:6'])
        }
        self.producer = dict(inventory={name: dict(
            passed=selection.canonical(record['passed']),
            skipped=None if name == 'xctest' else selection.canonical(record['skipped']))
            for name, record in self.inventory.items()})
        self.identity = 'NexGenVideoTests.ViewerTests/fit()/Viewer.swift:9:6'
        self.changes = {
            'Sources/Viewer.swift': dict(symbols=['Viewer'], reason='Command zero', suites=['ViewerTests']),
            'Tests/Viewer.swift': dict(symbols=['ViewerTests'], reason='New test', suites=['ViewerTests'],
                                       adds=[self.identity])
        }

    def select(self):
        return selection.select(self.inventory, self.changes, self.producer)

    def test_expansion_probe_keeps_the_same_identity_and_state_without_changing_the_control(self):
        before = 'Button("Open") {}\n  .reviewAcceptanceProbe("details.toggle", state: expanded)'
        after = before.replace('state: expanded', 'text: expanded ? "expanded" : "collapsed"')
        self.assertTrue(selection.probe_only(before, after))
        for edit in (after.replace('Open', 'Hide'), after.replace('details', 'other'),
                     after.replace('expanded ?', 'other ?'), after + '.disabled(true)', before):
            self.assertFalse(selection.probe_only(before, edit))
        self.assertFalse(selection.probe_only(after, before))

    def test_native_only_requires_an_exact_driver_without_test_callers_in_either_tree(self):
        path = 'Sources/NexGenVideo/App/FramesAcceptance.swift'
        evidence = dict(symbols=['FramesAcceptance'], cases=['frames'], blob='a' * 40, reason='Native driver')
        blob = '100644 blob ' + evidence['blob'] + '\t' + path
        absent = subprocess.CompletedProcess([], 1, b'', b'')
        caller = subprocess.CompletedProcess([], 0, b'Tests/Consumer.swift', b'')
        for results, valid in (([absent, absent], True), ([caller], False), ([absent, caller], False),
                               ([subprocess.CompletedProcess([], 128, b'', b'failure')], False)):
            with patch.object(selection, 'git', side_effect=['case "frames":', blob, 'enum FramesAcceptance {}']), \
                    patch.object(selection.subprocess, 'run', side_effect=results):
                if valid:
                    selection.check_native_harness('current', 'original', {path: evidence})
                else:
                    with self.assertRaises(ValueError):
                        selection.check_native_harness('current', 'original', {path: evidence})
        with patch.object(selection, 'git', side_effect=['case "frames":', blob]), self.assertRaises(ValueError):
            selection.check_native_harness('current', 'original', {path: dict(evidence, blob='b' * 40)})
        caller = 'enum FramesAcceptance { func run() { driver.publicAccessibility() } }'
        with patch.object(selection, 'git', side_effect=['case "frames":', blob, caller]), \
                self.assertRaises(ValueError):
            selection.check_native_harness('current', 'original', {path: dict(
                evidence, symbols=['FramesAcceptance', 'publicAccessibility'])})

    def test_a_listed_symbol_is_declared_by_its_file_not_only_called(self):
        source = 'struct Viewer {\n    let onSelect: () -> Void\n    private func row() { waitForPresentation() }\n}'
        for symbol in ('Viewer', 'onSelect', 'row'):
            self.assertTrue(selection.declares(source, symbol))
        for symbol in ('waitForPresentation', 'ro', 'View'):
            self.assertFalse(selection.declares(source, symbol))

    def test_select_independent_tests_and_keep_prior_skips_out_of_passes(self):
        phases = self.select()
        self.assertEqual(selection.phase_filters(dict(phases=phases)), {'app-swift-testing': 'ViewerTests'})
        self.assertEqual(phases['app-swift-testing']['execute'], [self.identity])
        for name, phase in phases.items():
            self.assertEqual(phase['retain'], self.inventory[name]['passed'])
            self.assertEqual(phase['skipped'], self.inventory[name]['skipped'])
        self.changes['Engine/Frame.swift'] = dict(symbols=['Frame'], reason='Shared frame ID',
                                                  suites=['FrameTests', 'UndoTests'])
        phases = self.select()
        self.assertEqual(phases['engine-swift-testing']['retain'], ['Engine.RenderTests/source()/Render.swift:3:6'])
        self.assertEqual(phases['xctest']['retain'], [])
        self.assertEqual(selection.phase_filters(dict(phases=phases)), {
            'app-swift-testing': 'ViewerTests', 'engine-swift-testing': 'FrameTests', 'xctest': 'UndoTests'})

    def test_reject_changed_discovery_skips_unclassified_input_and_duplicates(self):
        for suite in ['UnknownTests', 'OptionalTests']:
            with patch.dict(self.changes['Sources/Viewer.swift'], suites=[suite]), self.assertRaises(ValueError):
                self.select()
        with patch.dict(self.changes['Tests/Viewer.swift'], adds=[self.identity] * 2), self.assertRaises(ValueError):
            self.select()
        for name in self.inventory:
            for field in ('passed', 'skipped'):
                with self.subTest(name=name, field=field), patch.dict(self.inventory[name], {field: ['substitute']}), \
                        self.assertRaises(ValueError):
                    self.select()

    def test_select_one_case_in_a_shared_suite_and_reject_a_stale_location(self):
        ids = self.inventory['engine-swift-testing']['passed']
        ids.insert(1, 'Engine.FrameTests/path()/Frame.swift:5:6')
        self.producer['inventory']['engine-swift-testing']['passed'] = selection.canonical(ids)
        self.changes['Engine/Frame.swift'] = dict(symbols=['Frame.id'], reason='ID validation',
                                                 suites=[], tests=[ids[0]])
        phases = self.select()
        self.assertEqual(phases['engine-swift-testing']['execute'], [ids[0]])
        self.assertEqual(phases['engine-swift-testing']['retain'], ids[1:])
        self.assertEqual(selection.phase_filters(dict(phases=phases))['engine-swift-testing'],
                         r'Engine\.FrameTests/id\(\)')
        self.changes['Engine/Frame.swift']['tests'] = [ids[0].replace(':2:6', ':3:6')]
        with self.assertRaises(ValueError):
            self.select()

    def test_reject_incomplete_or_repeated_xctest(self):
        log = "Test Case '-[App.UndoTests testUndo]' started.\nTest Case '-[App.UndoTests testUndo]' passed (0.1 seconds).\n"
        self.assertEqual(selection.xctest_ids(log), self.inventory['xctest']['passed'])
        for bad in (log + log, log.splitlines()[0], log.replace('passed', 'failed'), ''):
            with self.assertRaises(ValueError):
                selection.xctest_ids(bad)

    def test_only_reviewed_tests_only_dispatch_can_select_a_baseline(self):
        request = dict(version='1.8.0', verified_pr_run_id='101', dry_run='true', artifact_only='true',
                       internal_image_only='true', internal_tests_only='true', internal_test_baseline_id='200')
        with patch.dict(os.environ, GITHUB_RUN_ID='201'):
            self.assertEqual(internal.dispatch(request, True), (101, 201))
            for bad in ['0', '200,201', '-3']:
                with self.assertRaises(ValueError):
                    internal.dispatch(dict(request, internal_test_baseline_id=bad), True)
            with self.assertRaises(ValueError):
                internal.dispatch(dict(request, internal_tests_only='false', internal_release_tests_run_id='201'), False)

    def test_reject_substituted_result_and_duplicate_credit_at_binding(self):
        inputs = dict(runID=201, sourceSHA='a' * 40)
        impact = dict(changes=self.changes, producer=self.producer)
        counts = dict(xctest=0, swiftTesting=1)
        framework = dict(passed=True, failures=[], startedRuns=counts, completedRuns=counts, expectedRuns=counts)
        events = dict(runStarted=1, runEnded=1, functionExecutions=1, discoveredFunctionIDs=[self.identity],
                      startedFunctionIDs=[self.identity], endedFunctionIDs=[self.identity], skippedFunctionIDs=[])
        phase = dict(name='app-swift-testing', command=['host', '--filter', 'ViewerTests', '--no-parallel'],
                     pid=13, exitCode=0, status='verified-execution', framework=framework, events=events,
                     originalHostReceipt=dict(completed=True, abiSucceeded=True, pid=13, sourceSHA=inputs['sourceSHA']))
        suite = dict(sourceSHA=inputs['sourceSHA'], configuration='release', completed=True, testExecutions=1,
                     scope='internal-selection', serialAppTests=True, filter={'app-swift-testing': 'ViewerTests'},
                     selection=selection.plan(inputs, impact, self.inventory), combinedFrameworks=framework,
                     phases=[phase], freshTestExecutions=1, reusedTestExecutions=4)
        with patch.object(selection, 'reviewed_delta', return_value=impact), \
                patch.object(selection, 'baseline', return_value=copy.deepcopy(self.inventory)) as original:
            selection.verify_selected(suite, inputs, authenticate=True)
            original.assert_called_once_with(self.producer)
            for record, change in [(suite, dict(reusedTestExecutions=5)), (phase, dict(exitCode=1)),
                                   (events, dict(endedFunctionIDs=[])), (phase, dict(status='skipped')),
                                   (events, dict(functionExecutions=2)), (suite, dict(phases=[])),
                                   (phase['originalHostReceipt'], dict(sourceSHA='b' * 40)),
                                   (suite['selection']['phases']['app-swift-testing'], dict(retain=[self.identity]))]:
                with self.subTest(change=change), patch.dict(record, change), self.assertRaises(ValueError):
                    selection.verify_selected(suite, inputs)
            with self.assertRaises(ValueError):
                internal.verify_suite(suite, inputs['sourceSHA'])
