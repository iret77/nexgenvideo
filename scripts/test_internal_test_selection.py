import copy
import os
import re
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

    story = 'Sources/NexGenVideo/Inspector/Cockpit/StoryPanelView.swift'
    peer = 'Sources/NexGenVideo/App/NativeAXPeer.swift'
    document = 'Sources/NexGenVideo/App/ArtifactDocumentAcceptance.swift'
    peer_tests = 'Tests/NexGenVideoTests/UI/SidebarTests.swift'
    planning = ['planning-100', 'planning-125', 'planning-150']

    def app(self, **fields):
        return {self.story: dict(dict(symbols=['body'], reason='Header trait', suites=['SidebarTests'],
                                      nativeCases=['planning'], nativeReason='Planning reads the Notes heading'),
                                 **fields)}

    def shared(self, **fields):
        return {self.peer: dict(dict(symbols=['NativeAXPeer'], reason='Reply shape', suites=['SidebarTests'],
                                     testFiles=[self.peer_tests], role='harness'), **fields)}

    def driver(self, **fields):
        return {self.document: dict(dict(symbols=['ArtifactDocumentAcceptance'], cases=['planning'],
                                         reason='Notes heading check'), **fields)}

    def native(self, changes=(), harness=(), sources=(), changed=None):
        files = {
            self.peer: '@MainActor\nenum NativeAXPeer {\n    static func read() {}\n}\n',
            self.document: '@MainActor\nenum ArtifactDocumentAcceptance {\n    static func run() { NativeAXPeer.read() }\n}\n',
            'Sources/NexGenVideo/App/WorkspaceUIAcceptance.swift':
                'enum WorkspaceUIAcceptance {\n    static func planning() { ArtifactDocumentAcceptance.run() }\n}\n',
            self.story: 'struct StoryPanelView {\n    var body: some View { Text("Notes").accessibilityAddTraits(.isHeader) }\n}\n',
            self.peer_tests: 'struct SidebarTests {\n    func reads() { NativeAXPeer.read() }\n}\n',
        }
        files.update(sources)

        def git(*args):
            if args[0] == 'ls-tree':
                return '\n'.join(sorted(files))
            self.assertEqual(args[0], 'show')
            return files[args[1].split(':', 1)[1]]

        def run(command, **_):
            self.assertEqual(command[:5], ['git', 'grep', '-l', '-w', '-E'])
            pattern = re.compile(r'\b(?:' + command[5] + r')\b')
            roots = tuple(root.rstrip('/') + '/' for root in command[command.index('--') + 1:])
            hits = ''.join('tree:' + path + '\n' for path, source in sorted(files.items())
                           if path.startswith(roots) and pattern.search(source))
            return subprocess.CompletedProcess(command, 0 if hits else 1, hits, '')
        impact = dict(changes=dict(changes), nativeHarness=dict(harness))
        with patch.object(selection, 'git', side_effect=git), patch.object(selection.subprocess, 'run', side_effect=run):
            return selection.native_selection('tree', impact, changed)

    def test_an_app_change_selects_exactly_its_native_cases(self):
        result = self.native(self.app())
        self.assertEqual(result['cases'], self.planning)
        self.assertEqual(result['byPath'], {self.story: dict(role='app', cases=['planning'],
                                                             reason='Planning reads the Notes heading', layout=True,
                                                             layoutReason='uses some View')})
        self.assertEqual(self.native(self.app(nativeCases=['planning', 'embeddedtools']))['cases'],
                         ['embeddedtools-150'] + self.planning)
        self.assertEqual(self.native(self.app(nativeCases=[]))['cases'], [])

    def test_a_shared_harness_change_selects_no_case_and_only_its_unit_suites(self):
        result = self.native(self.shared())
        self.assertEqual(result['cases'], [])
        self.assertEqual(result['byPath'][self.peer], dict(role='harness', cases=[], reason='Reply shape', layout=True,
                                                           layoutReason='in doubt: no rule names it logic'))
        phases = selection.select(self.inventory, self.shared(), self.producer)
        self.assertEqual(selection.phase_filters(dict(phases=phases)), {'app-swift-testing': 'SidebarTests'})

    def test_a_shared_harness_change_without_unit_coverage_needs_native_cases(self):
        uncovered = self.shared(symbols=['NativeAXPeer', 'clickOverviewRow'])
        with self.assertRaisesRegex(ValueError, 'without unit coverage needs native cases: ' + self.peer + r' \(clickOverviewRow\)'):
            self.native(uncovered)
        with self.assertRaisesRegex(ValueError, 'without unit coverage'):
            self.native(self.shared(testFiles=[]))
        private = {self.peer: 'enum NativeAXPeer {\n    static func read() { entry() }\n    private static func entry() {}\n}\n'}
        self.assertEqual(self.native(self.shared(symbols=['NativeAXPeer', 'entry']), sources=private)['cases'], [])
        with self.assertRaisesRegex(ValueError, r'\(entry\)'):
            self.native(self.shared(symbols=['NativeAXPeer', 'entry']),
                        sources={self.peer: 'enum NativeAXPeer {\n    static func read() { entry() }\n    static func entry() {}\n}\n'})
        covered = self.shared(symbols=['NativeAXPeer', 'clickOverviewRow'], nativeCases=['embeddedtools', 'performanceroles'],
                              nativeReason='The overview click race occurred in these cases')
        self.assertEqual(self.native(covered)['cases'], ['embeddedtools-150', 'performanceroles-100', 'performanceroles-150'])

    long_view = 'Sources/NexGenVideo/Inspector/Cockpit/ReviewPanelView.swift'
    long_store = 'Sources/NexGenVideo/Agent/Pipeline/PipelineReviewStore.swift'

    def long_change(self, path, cases=('filmreview',)):
        return {path: dict(symbols=['Review'], reason='Review', suites=['SidebarTests'], nativeCases=list(cases),
                           nativeReason='Film review reads the review panel')}

    def long_sources(self):
        return {self.long_view: 'import SwiftUI\nstruct Review: View {\n    var body: some View { EmptyView() }\n}\n',
                self.long_store: 'import Foundation\nstruct Review {\n    func write(_ data: Data) throws {}\n}\n'}

    def test_a_view_change_selects_150_and_100_for_a_long_case(self):
        result = self.native(self.long_change(self.long_view), sources=self.long_sources())
        self.assertEqual(result['cases'], ['filmreview-100', 'filmreview-150'])
        reasons = {entry['id']: entry['reason'] for entry in result['entries']}
        self.assertEqual(reasons['filmreview-150'], 'long case: 150 % always runs; selected by ' + self.long_view)
        self.assertEqual(reasons['filmreview-100'],
                         'long case: 100 % because the change touches layout-relevant ' + self.long_view + ' (imports SwiftUI)')
        self.assertEqual([(entry['case'], entry['scale']) for entry in result['entries']],
                         [('filmreview', 1.0), ('filmreview', 1.5)])
        self.assertTrue(result['byPath'][self.long_view]['layout'])
        self.assertEqual([run['entries'] for run in result['runs']], [['filmreview-150', 'filmreview-100']])

    def test_a_logic_only_change_selects_only_150_for_a_long_case(self):
        result = self.native(self.long_change(self.long_store, ('filmreview', 'hoststates')), sources=self.long_sources())
        self.assertEqual(result['cases'], ['filmreview-150', 'hoststates-150'])
        self.assertFalse(result['byPath'][self.long_store]['layout'])
        # One layout-relevant file in the change adds 100 % to every selected long case, also one it does not select.
        both = {**self.long_change(self.long_store, ('filmreview', 'hoststates')), **self.long_change(self.long_view, ('planning',))}
        self.assertEqual(self.native(both, sources=self.long_sources())['cases'],
                         ['filmreview-100', 'filmreview-150', 'hoststates-100', 'hoststates-150'] + self.planning)
        for long_case in ('filmreview', 'hoststates', 'corefilmreview', 'performance', 'frames', 'performanceroles'):
            with self.subTest(case=long_case):
                selected = self.native(self.long_change(self.long_view, (long_case,)), sources=self.long_sources())
                self.assertNotIn(long_case + '-125', selected['cases'])
                self.assertEqual(self.native(self.long_change(self.long_store, (long_case,)),
                                             sources=self.long_sources())['cases'], [long_case + '-150'])

    def test_a_short_case_always_gets_every_scale(self):
        for path in (self.long_view, self.long_store):
            with self.subTest(path=path):
                result = self.native(self.long_change(path, ('planning',)), sources=self.long_sources())
                self.assertEqual(result['cases'], self.planning)
                self.assertTrue(all(entry['reason'].startswith('short case: every scale') for entry in result['entries']))

    def test_layout_classification_covers_views_tokens_fonts_geometry_and_text(self):
        layout = {'Sources/NexGenVideo/UI/AppTheme.swift': 'enum Spacing {}\n',
                  'Sources/NexGenVideo/Resources/Fonts/Inter.ttf': '',
                  'Sources/NexGenVideo/Resources/Localizable.xcstrings': '',
                  'Sources/NexGenVideo/Inspector/Row.swift': '@preconcurrency import AppKit\n',
                  'Sources/NexGenVideo/Agent/Panel/Label.swift': 'let title = String(localized: "Review")\n',
                  'Sources/NexGenVideo/Timeline/Lane.swift': 'func lane() -> CGRect { .zero }\n',
                  'Sources/NexGenVideo/Editor/Padding.swift': 'let inset = AppTheme.Spacing.md\n',
                  'Sources/NexGenVideo/Utilities/Constants.swift': 'enum AutoScroll {\n    static let edge: CGFloat = 56\n}\n',
                  'Sources/NexGenVideo/Models/Timeline.swift': 'struct Track {\n    static let displayHeight: CGFloat = 50\n}\n',
                  'Sources/NexGenVideo/Utilities/Plain.swift': 'import Foundation\nenum Plain {}\n'}
        for path, source in layout.items():
            with self.subTest(path=path):
                self.assertTrue(selection.layout_class(path, source)[0])
        self.assertEqual(selection.layout_class('Sources/NexGenVideo/Utilities/Plain.swift', 'enum Plain {}\n'),
                         (True, 'in doubt: no rule names it logic'))
        for path, source in {'Engine/Sources/NexGenEngine/Timing.swift': 'import Foundation\nstruct Timing {}\n',
                             'Sources/NexGenVideo/Agent/Pipeline/Writer.swift': 'import AVFoundation\nenum Writer {}\n',
                             'Sources/NexGenVideo/Export/PipelineDeliveryStore.swift': 'enum PipelineDeliveryStore {}\n'}.items():
            with self.subTest(path=path):
                self.assertFalse(selection.layout_class(path, source)[0])

    def test_an_unclassifiable_app_file_fails_the_selection(self):
        for path in ('Sources/NexGenVideo/Resources/phase.yaml', 'Sources/NexGenVideo/Shaders/Blur.metal', 'docs/a.swift'):
            with self.subTest(path=path), self.assertRaisesRegex(ValueError, 'No layout rule for .*' + re.escape(path)):
                selection.layout_class(path, '')
        with self.assertRaisesRegex(ValueError, 'No layout rule for app file Sources/NexGenVideo/Resources/phase.yaml'):
            self.native(self.app(), changed={self.story, 'Sources/NexGenVideo/Resources/phase.yaml'})

    def test_a_harness_file_whose_own_case_driver_changes_selects_that_case(self):
        self.assertEqual(self.native(harness=self.driver())['cases'], self.planning)
        changed = self.shared(nativeCases=['planning'], nativeReason='The planning reply check changes')
        self.assertEqual(self.native(changed)['cases'], self.planning)
        with self.assertRaises(ValueError):
            self.native(self.shared(nativeCases=['planning']))
        result = self.native({**self.app(), **self.shared()}, self.driver())
        self.assertEqual(result['cases'], self.planning)
        self.assertEqual({path: record['role'] for path, record in result['byPath'].items()},
                         {self.story: 'app', self.peer: 'harness', self.document: 'harness'})

    def test_a_harness_claim_with_an_app_consumer_fails(self):
        consumer = {self.story: 'struct StoryPanelView {\n    var body: Text { Text(NativeAXPeer.read()) }\n}\n'}
        with self.assertRaisesRegex(ValueError, 'app consumer: ' + self.peer + ' via ' + self.story):
            self.native(self.shared(), sources=consumer)
        with self.assertRaisesRegex(ValueError, 'app consumer: ' + self.document + ' via ' + self.story):
            self.native(harness=self.driver(), sources={self.story: 'let story = ArtifactDocumentAcceptance.self\n'})
        self.native(harness=self.driver(role='app'), sources={self.story: 'let story = ArtifactDocumentAcceptance.self\n'})
        extension = {self.peer: 'extension NSView {\n    func peerFrame() {}\n}\n'}
        self.assertEqual(self.native(self.shared(), sources=extension)['cases'], [])
        with self.assertRaisesRegex(ValueError, 'app consumer: ' + self.peer + ' via ' + self.story):
            self.native(self.shared(), sources={**extension, self.story: 'let frame = view.peerFrame()\n'})
        self.assertEqual(selection.harness_names(
            '@MainActor\nfinal class Driver {}\nprivate protocol Surface {}\nextension NSHostingView: Surface {}\n'
            'extension Driver {\n    func own() {}\n}\nextension NSView {\n    func peerFrame() {}\n'
            '    private func hiddenFrame() {}\n}\n'), {'Driver', 'peerFrame'})

    def test_the_reviewed_tree_binds_the_original_checkout(self):
        impact = dict(producer=dict(sourceSHA='a' * 40, treeSHA='b' * 40), changes={}, reviewedTooling={})
        answers = {'rev-parse': 'c' * 40}
        with patch.object(selection, 'git', side_effect=lambda *args: answers[args[0]]), \
                patch.object(selection.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)), \
                self.assertRaisesRegex(ValueError, 'Original test checkout differs'):
            selection.review_tree('tree', impact)

    def test_a_candidate_scope_reviews_only_its_own_changes(self):
        impact = dict(producer=dict(sourceSHA='a' * 40, treeSHA='b' * 40), changes={}, nativeHarness={},
                      reviewedTooling={'scripts/tool.py': 'e' * 40})
        answers = {'rev-parse': 'b' * 40, 'show': '', 'diff': 'Sources/Base.swift\0scripts/tool.py\0scripts/fixtures/internal-test-impact.json\0'}
        with patch.object(selection, 'git', side_effect=lambda *args: answers[args[0]]), \
                patch.object(selection.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)):
            with self.assertRaisesRegex(ValueError, r"Unreviewed Release test delta: \['Sources/Base.swift'\]"):
                selection.review_tree('tree', impact)
            with self.assertRaisesRegex(ValueError, r"Unreviewed candidate change: \['Sources/Base.swift'\]"):
                selection.review_tree('tree', impact, {'Sources/Base.swift'})
            with self.assertRaisesRegex(ValueError, 'Unreviewed tooling change: scripts/tool.py'):
                selection.review_tree('tree', impact, {'scripts/tool.py'})

    plist = ('<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0">\n<dict>\n'
             '\t<key>CFBundleShortVersionString</key>\n\t<string>1.8.0</string>\n'
             '\t<key>CFBundleVersion</key>\n\t<string>{}</string>\n</dict>\n</plist>\n')

    def build_base(self, after, base=None, built='176'):
        path = selection.BUILD_BASE
        impact = dict(producer=dict(sourceSHA='a' * 40, treeSHA='b' * 40, build=built), changes={}, nativeHarness={},
                      reviewedTooling={}, buildBase={path: 'f' * 40} if base is None else base)
        sources = {'a' * 40: self.plist.format(175), 'tree': after}

        def git(*args):
            if args[0] == 'show':
                return sources[args[1].split(':', 1)[0]]
            return {'rev-parse': 'b' * 40, 'ls-tree': '100644 blob ' + 'f' * 40 + '\t' + path,
                    'diff': path + '\0' + selection.IMPACT + '\0'}[args[0]]
        with patch.object(selection, 'git', side_effect=git), \
                patch.object(selection.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)):
            selection.review_tree('tree', impact)

    def test_a_follow_up_build_base_passes_only_as_the_producer_build(self):
        self.build_base(self.plist.format(176))
        for after in (self.plist.format(177), self.plist.format(175), self.plist.format('176 '),
                      self.plist.format(176).replace('1.8.0', '1.8.1')):
            with self.assertRaisesRegex(ValueError, 'Build base differs from the producer build'):
                self.build_base(after)
        with self.assertRaisesRegex(ValueError, 'Build base differs from the producer build'):
            self.build_base(self.plist.format(177), built='177')
        with self.assertRaisesRegex(ValueError, 'Build base differs from the producer build'):
            self.build_base(self.plist.format(176).replace('</dict>', '\t<key>LSUIElement</key>\n\t<true/>\n</dict>'))
        with self.assertRaisesRegex(ValueError, r"Unreviewed Release test delta: \['Sources/NexGenVideo/Resources/Info.plist'\]"):
            self.build_base(self.plist.format(176), base={})
        with self.assertRaisesRegex(ValueError, 'Unreviewed build base'):
            self.build_base(self.plist.format(176), base={selection.BUILD_BASE: 'e' * 40})

    def test_a_rewritten_test_file_runs_its_suites_fresh_at_their_new_positions(self):
        inventory = dict(self.inventory, **{'app-swift-testing': dict(
            passed=['App.MenuTests/open()/Menu.swift:3:6', 'App.SidebarTests/extra()/SidebarExtra.swift:2:6',
                    'App.SidebarTests/hide()/Sidebar.swift:9:6', 'App.SidebarTests/show()/Sidebar.swift:5:6'],
            skipped=[])})
        producer = dict(inventory={name: dict(passed=selection.canonical(record['passed']),
                                              skipped=None if name == 'xctest' else selection.canonical(record['skipped']))
                                   for name, record in inventory.items()})
        shifted = 'App.SidebarTests/show()/Sidebar.swift:7:6'
        changes = {'Tests/App/Sidebar.swift': dict(symbols=['SidebarTests'], reason='Moved control', suites=['SidebarTests'],
                                                   rewritten=[shifted])}
        app = selection.select(inventory, changes, producer)['app-swift-testing']
        self.assertEqual(app['execute'], ['App.SidebarTests/extra()/SidebarExtra.swift:2:6', shifted])
        self.assertEqual(app['retain'], ['App.MenuTests/open()/Menu.swift:3:6'])
        with self.assertRaisesRegex(ValueError, 'Unexpected rewritten test file'):
            selection.select(inventory, {'Tests/App/Sidebar.swift': dict(changes['Tests/App/Sidebar.swift'], suites=['MenuTests'])},
                             producer)

    def rewritten(self, change, before=None, users=''):
        path = 'Tests/App/Sidebar.swift'
        sources = {'a' * 40: before or 'struct SidebarTests {\n    @Test func show() {}\n    @Test func hide() {}\n}\n',
                   'tree': 'struct SidebarTests {\n    // Moved\n    @Test func show() {}\n}\n'}
        impact = dict(producer=dict(sourceSHA='a' * 40, treeSHA='b' * 40), nativeHarness={}, reviewedTooling={},
                      changes={path: dict(dict(blob='f' * 40, symbols=['SidebarTests'], reason='Moved control',
                                               suites=['SidebarTests']), **change)})

        def git(*args):
            if args[0] == 'show':
                return sources[args[1].split(':', 1)[0]]
            return {'rev-parse': 'b' * 40, 'ls-tree': '100644 blob ' + 'f' * 40 + '\t' + path,
                    'diff': path + '\0' + selection.IMPACT + '\0'}[args[0]]
        def run(command, **_):
            if command[:2] != ['git', 'grep']:
                return subprocess.CompletedProcess(command, 0)
            revision = command[command.index('--') - 1]
            hits = revision + ':' + path + '\n' + ''.join(revision + ':' + user + '\n' for user in users.split())
            return subprocess.CompletedProcess(command, 0, hits, '')
        with patch.object(selection, 'git', side_effect=git), \
                patch.object(selection.subprocess, 'check_output', side_effect=lambda command, **_: git(*command[1:]).encode()), \
                patch.object(selection.subprocess, 'run', side_effect=run):
            selection.review_tree('tree', impact)

    def test_only_a_listed_rewritten_test_file_may_change_in_place(self):
        shifted = 'App.SidebarTests/show()/Sidebar.swift:3:6'
        self.rewritten(dict(rewritten=[shifted]))
        with self.assertRaisesRegex(ValueError, 'Rewritten test declarations differ'):
            self.rewritten(dict(rewritten=['App.SidebarTests/show()/Sidebar.swift:2:6']))
        with self.assertRaisesRegex(ValueError, 'Rewritten test declarations differ'):
            self.rewritten(dict(rewritten=[shifted, 'App.SidebarTests/hide()/Sidebar.swift:4:6']))
        with self.assertRaisesRegex(ValueError, 'Rewritten test declarations differ'):
            self.rewritten(dict(rewritten=[shifted]), before='struct SidebarTests {\n    @Test func show() {}\n}\n'
                           'struct GoneTests {\n    @Test func gone() {}\n}\n')
        with self.assertRaisesRegex(ValueError, 'Existing test source must remain unchanged'):
            self.rewritten(dict(adds=[shifted]))
        with self.assertRaisesRegex(ValueError, 'Unreviewed source change'):
            self.rewritten(dict(rewritten=[shifted], blob='e' * 40))
        with self.assertRaisesRegex(ValueError, 'Rewritten test file has another test consumer'):
            self.rewritten(dict(rewritten=[shifted]), users='Tests/App/Menu.swift')

    def test_a_base_without_candidate_changes_fails(self):
        impact = dict(producer=dict(sourceSHA='a' * 40), changes={}, nativeHarness={})
        with patch.object(selection, 'impact_at', return_value=impact), patch.object(selection, 'review_tree'), \
                patch.object(selection, 'git', return_value='scripts/fixtures/internal-test-impact.json\0'), \
                patch.object(selection.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)), \
                self.assertRaisesRegex(ValueError, 'already contains the candidate'):
            selection.native_cases('tree', 'd' * 40)

    def test_a_helper_used_only_by_harness_code_joins_the_harness(self):
        helper = 'Sources/NexGenVideo/App/RecordingRuntime.swift'
        sources = {helper: 'enum RecordingRuntime {\n    static func run() { NativeAXPeer.read() }\n}\n',
                   self.document: 'enum ArtifactDocumentAcceptance {\n    static func run() { RecordingRuntime.run() }\n}\n'}
        self.assertEqual(self.native(self.shared(), sources=sources)['cases'], [])
        sources[self.story] = 'struct StoryPanelView {\n    var body: Text { Text(RecordingRuntime.run()) }\n}\n'
        with self.assertRaisesRegex(ValueError, 'app consumer: ' + self.peer + ' via ' + helper):
            self.native(self.shared(), sources=sources)

    def test_only_the_candidates_own_changes_select_cases(self):
        both = {**self.app(), **self.shared(nativeCases=['storyboard'], nativeReason='Own storyboard check')}
        self.assertEqual(self.native(both, changed={self.peer})['cases'], ['storyboard-100', 'storyboard-125', 'storyboard-150'])
        self.assertEqual(self.native(both, changed={self.story, 'scripts/tool.py'})['cases'], self.planning)
        with self.assertRaisesRegex(ValueError, 'Unclassified candidate change'):
            self.native(both, changed={'Sources/NexGenVideo/UI/Other.swift'})
        # An entry of the base outside the candidate's delta is neither checked nor selecting.
        base_only = {**self.app(nativeCases=None), **self.shared(nativeCases=['storyboard'], nativeReason='Own storyboard check')}
        self.assertEqual(self.native(base_only, changed={self.peer})['cases'], ['storyboard-100', 'storyboard-125', 'storyboard-150'])
        with self.assertRaisesRegex(ValueError, 'without native cases'):
            self.native(base_only, changed={self.story})

    def test_an_app_change_needs_native_cases_and_a_reason(self):
        for field in ('nativeCases', 'nativeReason'):
            change = self.app()
            del change[self.story][field]
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, 'without native cases'):
                self.native(change)
        with self.assertRaises(ValueError):
            self.native(self.app(nativeReason=' '))

    def test_an_unknown_native_case_fails(self):
        for changes, harness in ((self.app(nativeCases=['nocase']), {}), (self.app(nativeCases=['planning'] * 2), {}),
                                 (self.shared(nativeCases=['nocase'], nativeReason='Own check'), {}),
                                 ({}, self.driver(cases=['nocase']))):
            with self.subTest(changes=changes, harness=harness), self.assertRaisesRegex(ValueError, 'Unknown native case'):
                self.native(changes, harness)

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
