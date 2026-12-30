import copy
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tarfile
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import zipfile


DIRECTORY = Path(__file__).parent / 'external-gui'
sys.path.insert(0, str(DIRECTORY))
try:
    import transport
    import transport_fixture
finally:
    sys.path.pop(0)


class ExternalTransportTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def element(self, label, frame, **extra):
        return {'title': '', 'label': label, 'value': '', 'identifier': '', 'enabled': True, 'hittable': True,
                'frame': frame} | extra

    def clock(self, frame):
        return f'{frame // 108000:02}:{frame // 1800 % 60:02}:{frame // 30 % 60:02}:{frame % 30:02}'

    def cursor(self, frame, *, combined=False, duration=True, stable=False):
        text = self.clock(frame) + (' / 00:00:04:00' if combined else '')
        field = self.element(text, [20, 100, 180 if combined else 110, 20])
        candidates = [{'element': field, 'tokens': [frame, 120] if combined else [frame]}]
        if duration and not combined:
            candidates.append({'element': self.element('00:00:04:00', [200, 100, 110, 20]), 'tokens': [120]})
        result = {'frame': frame, 'role': 'left-current-cursor', 'field': field,
                  'startControl': self.element('Go to Start', [400, 100, 20, 20]), 'candidates': candidates}
        if stable:
            result.update(observations=6, stableSeconds=.6)
        return result

    def capture(self, label):
        image = self.root / (label + '.png'); image.write_bytes(b'\x89PNG\r\n\x1a\n' + label.encode())
        tree = self.root / (label + '.txt'); tree.write_text('Application public XCTest tree ' + label)
        return {'screenshot': image.name, 'screenshotSHA256': transport.journey.sha256(image),
                'accessibility': tree.name, 'accessibilitySHA256': transport.journey.sha256(tree)}

    def sequence(self):
        rows = []; actions = [{'kind': 'text', 'text': '/actual/project/path', 'identifier': 'goTo', 'label': '', 'time': 995},
                              {'kind': 'click', 'target': 'visible timeline canvas', 'x': 24, 'y': 500, 'time': 996},
                              {'kind': 'click', 'target': 'Default layout', 'time': 999},
                              {'kind': 'click', 'target': 'Film Preview focus', 'time': 1002},
                              {'kind': 'click', 'target': 'View', 'time': 1002.5},
                              {'kind': 'click', 'target': 'Maximize Focused Panel', 'time': 1003}]
        for surface in transport.SURFACES:
            if surface == 'theater-timeline':
                actions += [{'kind': 'key', 'key': 'escape', 'modifiers': 0, 'time': 1010},
                            {'kind': 'click', 'target': 'Theater', 'time': 1013}]
            for ordinal, target in enumerate((0, 120, 0)):
                before = 1 if ordinal == 0 else 0 if ordinal == 1 else 120
                label = 'Go to End' if target == 120 else 'Go to Start'
                actions.append({'kind': 'click', 'target': label,
                                'time': (1006 if surface == 'maximized-timeline-preview' else 1014) + ordinal})
                name = surface + '-' + str(ordinal)
                rows.append({'stage': name, 'surface': surface, 'endpointOrdinal': ordinal, 'targetFrame': target,
                             'paused': True, 'before': self.cursor(before), 'after': self.cursor(target, stable=True),
                             'control': self.element(label, [560 if target == 120 else 400, 100, 20, 20]),
                             'window': self.element('NexGenVideo — External GUI', [0, 0, 1024, 768]),
                             'actionCount': len(actions), 'beforeEvidence': self.capture(name + '-before'),
                             'evidence': self.capture(name + '-after')})
        self.geometry_fixture()
        return {'schema': 'nexgenvideo/external-transport/1', 'stages': rows, 'actions': actions}

    def geometry_fixture(self):
        phases = {}
        for phase, instant, count in [('before', 1000, 3), ('maximized', 1004, 6), ('restored', 1011, 10)]:
            large = phase == 'maximized'
            def node(path, kind, label, frame, **extra):
                return self.element(label, frame, **extra) | {'path': path,
                    'parent': path.rsplit('/', 1)[0] if '/' in path else None, 'type': kind}
            nodes = [node('w', 'window', '', [0, 0, 1024, 768], title='NexGenVideo — External GUI'),
                     node('w/0', 'group', '', [0, 0, 1024, 768]),
                     node('w/0/0', 'staticText', 'Project External GUI', [20, 10, 200, 20]),
                     node('w/0/1', 'splitGroup', '', [0, 40, 1024, 680]),
                     node('w/0/2', 'button', 'Budget', [10, 740, 120, 20]),
                     node('w/0/1/0', 'group', '', [2, 42, 1020, 676] if large else [310, 45, 400, 400]),
                     node('w/0/1/0/0', 'staticText', 'Film Preview', [320, 50, 100, 20]),
                     node('w/0/1/0/1', 'button', 'Go to Start', [400, 100 if large else 400, 20, 20]),
                     node('w/0/1/0/2', 'button', 'Go to End', [560, 100 if large else 400, 20, 20]),
                     node('w/0/1/1', 'group', '', [5, 45, 295, 400]),
                     node('w/0/1/1/0', 'button', 'Assets', [10, 50, 80, 20], hittable=not large),
                     node('w/0/1/2', 'group', '', [5, 450, 1014, 260]),
                     node('w/0/1/2/0', 'button', 'Pointer (V)', [10, 460, 80, 20], hittable=not large)]
            phases[phase] = [{'phase': phase, 'time': instant + index, 'nodes': copy.deepcopy(nodes),
                              'selectedPreviewPath': 'w/0/1/0', 'modalCounts': {'sheets': 0, 'alerts': 0, 'dialogs': 0},
                              'evidence': self.capture('geometry-' + phase + '-' + str(index)), 'actionCount': count}
                             for index in range(2)]
        self.write_geometry(phases)
        return phases

    def write_geometry(self, phases):
        (self.root / 'geometry.json').write_text(json.dumps({'schema': 'nexgenvideo/public-preview-geometry/1', 'phases': phases}))
        (self.root / 'geometry-samples.json').write_text(json.dumps({'schema': 'nexgenvideo/public-preview-geometry-samples/1',
            'samples': [observation for pair in phases.values() for observation in pair]}))

    def write(self, record):
        (self.root / 'journey.json').write_text(json.dumps(record))

    def test_six_nontrivial_public_actions_require_both_surfaces(self):
        record = self.sequence(); self.write(record)
        self.assertEqual(transport.validate_actions(self.root), record)
        record['stages'][3]['surface'] = 'regular-preview'
        self.write(record)
        with self.assertRaises(ValueError):
            transport.validate_actions(self.root)

    def test_noop_reversed_callbacks_and_last_sample_instead_of_end_fail(self):
        original = self.sequence()
        for target in (0, 119):
            record = copy.deepcopy(original)
            record['stages'][1]['after'] = self.cursor(target, stable=True)
            self.write(record)
            with self.subTest(end=target), self.assertRaises(ValueError):
                transport.validate_actions(self.root)
        record = copy.deepcopy(original); record['stages'][0]['before'] = self.cursor(0)
        self.write(record)
        with self.assertRaises(ValueError):
            transport.validate_actions(self.root)

    def test_cursor_binding_cannot_substitute_static_duration_or_conflicting_value(self):
        for record in [self.cursor(7), self.cursor(7, combined=True), self.cursor(7, duration=False)]:
            self.assertEqual(transport.cursor(record), 7)
        record = self.cursor(7); record['field'] = record['candidates'][1]['element']
        with self.assertRaises(ValueError):
            transport.cursor(record)
        record = self.cursor(7); record['field']['value'] = '00:00:04:00'
        with self.assertRaises(ValueError):
            transport.cursor(record)
        record = self.cursor(120, duration=False); record['candidates'][0]['element']['frame'][0] = 500
        with self.assertRaises(ValueError):
            transport.cursor(record)

    def test_incomplete_unstable_disabled_hidden_and_off_window_actions_fail(self):
        original = self.sequence()
        mutations = [lambda r: r['stages'].pop(),
                     lambda r: r['stages'][0]['after'].update(observations=1),
                     lambda r: r['stages'][0]['after'].update(stableSeconds=.49),
                     lambda r: r['stages'][0]['control'].update(enabled=False),
                     lambda r: r['stages'][0]['control'].update(hittable=False),
                     lambda r: r['stages'][0]['control'].update(frame=[1100, 100, 20, 20]),
                     lambda r: r['stages'][0]['control'].update(label='Go to End'),
                     lambda r: r['stages'][1]['before'].update(frame=3),
                     lambda r: r['stages'][0]['after']['field'].update(frame=[float('nan'), 0, 10, 10])]
        for mutation in mutations:
            record = copy.deepcopy(original); mutation(record); self.write(record)
            with self.subTest(mutation=mutations.index(mutation)), self.assertRaises(ValueError):
                transport.validate_actions(self.root)

    def test_missing_real_action_or_reused_changed_capture_fails(self):
        original = self.sequence()
        record = copy.deepcopy(original); record['actions'][record['stages'][0]['actionCount'] - 1]['target'] = 'unrelated control'; self.write(record)
        with self.assertRaises(ValueError):
            transport.validate_actions(self.root)
        record = copy.deepcopy(original); record['stages'][1]['evidence'] = record['stages'][0]['evidence']; self.write(record)
        with self.assertRaises(ValueError):
            transport.validate_actions(self.root)
        self.write(original)
        (self.root / original['stages'][0]['evidence']['screenshot']).write_bytes(b'replaced')
        with self.assertRaises(ValueError):
            transport.validate_actions(self.root)

    def fixture(self):
        project = self.root / 'External GUI.ngv'; project.mkdir()
        source = project / 'media/source.mp4'; source.parent.mkdir(); source.write_bytes(b'original actual source fixture')
        timeline = {'fps': 30, 'width': 320, 'height': 180,
                    'tracks': [{'clips': [{'startFrame': 0, 'durationFrames': 120, 'trimStartFrame': 0, 'trimEndFrame': 0, 'speed': 1}]}]}
        (project / 'project.json').write_text(json.dumps(timeline))
        (project / 'media.json').write_text('{"entries":[]}')
        (project / 'ngv.json').write_text('{"id":"fixture-only"}')
        expected = {'schema': 'nexgenvideo/transport-fixture/1', 'projectFiles': transport.project_files(project),
                    'projectTreeSHA256': transport.journey.tree_sha256(project), 'sourceSHA256': transport.journey.sha256(source),
                    'sourceRelativePath': 'media/source.mp4',
                    'fps': 30, 'endFrame': 120, 'sourceFrames': 120}
        return project, source, expected, timeline

    def test_fixed_oracle_comes_from_unchanged_project_and_local_media(self):
        project, source, expected, timeline = self.fixture()
        self.assertEqual(transport.fixture_identity(project, source, expected), expected)
        source.write_bytes(b'changed media')
        with self.assertRaises(ValueError):
            transport.fixture_identity(project, source, expected)

    def test_new_project_truth_or_another_endpoint_cannot_replace_the_declared_fixture(self):
        project, source, expected, timeline = self.fixture()
        for key, value in [('startFrame', 1), ('durationFrames', 119), ('trimStartFrame', 1), ('speed', 2)]:
            changed = copy.deepcopy(timeline); changed['tracks'][0]['clips'][0][key] = value
            (project / 'project.json').write_text(json.dumps(changed))
            binding = expected | {'projectFiles': transport.project_files(project), 'projectTreeSHA256': transport.journey.tree_sha256(project)}
            with self.subTest(key=key), self.assertRaises(ValueError):
                transport.fixture_identity(project, source, binding)

    def test_completed_working_project_cannot_adopt_changed_media_or_added_resources(self):
        project, source, expected, _ = self.fixture()
        before = transport.project_observation(project, expected)
        transport.verify_working_project(project, expected, before, dict(before))
        original = source.read_bytes()
        source.write_bytes(b'changed working medium with the same canonical JSON')
        after = transport.project_observation(project, expected)
        self.assertEqual(after['projectFiles'], before['projectFiles'])
        with self.assertRaises(ValueError):
            transport.verify_working_project(project, expected, before, after)
        with self.assertRaises(ValueError):
            transport.verify_working_project(project, expected, before, before)
        source.write_bytes(original)
        resource = project / 'extra-resource.bin'; resource.write_bytes(b'unexpected project bytes')
        after = transport.project_observation(project, expected)
        self.assertEqual(after['sourceSHA256'], before['sourceSHA256'])
        with self.assertRaises(ValueError):
            transport.verify_working_project(project, expected, before, after)

    def journey_repository(self):
        """A history with the image commit, newer checks and a checkout that is newer still."""
        repository = self.root / 'repository'
        def git(*arguments):
            return subprocess.run(['git', '-C', repository, '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', *arguments],
                                  check=True, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30).stdout.strip()
        journey = transport.journey
        for name in {'scripts/external-gui/' + name for name in journey.TEST_INPUTS} | set(journey.SHARED_INPUTS):
            target = repository / name; target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(journey.REPOSITORY / name, target)
        git('init', '-q'); git('add', '.'); git('commit', '-q', '-m', 'image')
        commits = [git('rev-parse', 'HEAD')]
        for label in ('signed check', 'transport check'):
            workflow = repository / '.github/workflows/diagnostic-acceptance.yml'
            workflow.parent.mkdir(parents=True, exist_ok=True); workflow.write_text('# ' + label)
            git('add', '.'); git('commit', '-q', '-m', label)
            commits.append(git('rev-parse', 'HEAD'))
        git('checkout', '-q', '--orphan', 'foreign'); git('commit', '-q', '-m', 'foreign')
        foreign = git('rev-parse', 'HEAD'); git('checkout', '-q', '--detach', commits[-1])
        return repository, commits, foreign

    def complete_journey(self, repository, revision, source, run_id, dmg, app_tree):
        """The whole evidence of one passed journey, as the signed check uploads it."""
        journey = transport.journey
        evidence = self.root / 'evidence'; evidence.mkdir()
        write = lambda name, value: journey.write_json(evidence / name, value)
        project = evidence / 'External GUI.ngv'; (project / 'media').mkdir(parents=True)
        (evidence / 'GUI acceptance source.mp4').write_bytes(b'original actual source fixture')
        shutil.copyfile(evidence / 'GUI acceptance source.mp4', project / 'media/source.mp4')
        clip = {'mediaRef': 'asset', 'startFrame': 0, 'durationFrames': 120, 'trimStartFrame': 0, 'trimEndFrame': 0, 'speed': 1}
        timeline = lambda clips: {'fps': 30, 'width': 320, 'height': 180, 'tracks': [{'clips': clips}]}
        journey.write_json(project / 'project.json', timeline([clip]))
        (project / 'media.json').write_text('{"entries":[]}'); (project / 'ngv.json').write_text('{"id":"fixture-only"}')
        write('media-import-project.json', timeline([]))
        write('media-import-media.json', {'entries': [{'id': 'asset', 'originalFilename': 'GUI acceptance source.mp4',
                                                       'source': {'project': {'relativePath': 'media/source.mp4'}}}]})
        for name in ('source-insert', 'timeline-undo', 'reopen'):
            write(name + '-project.json', timeline([clip]))
        write('timeline-split-project.json', timeline([clip | {'durationFrames': 30, 'trimEndFrame': 90},
                                                       clip | {'startFrame': 30, 'durationFrames': 90, 'trimStartFrame': 30}]))
        (evidence / 'user-export.mp4').write_bytes(b'export')
        movie = journey.sha256(evidence / 'user-export.mp4')
        stages = []
        for name in journey.STAGES:
            (evidence / (name + '.png')).write_bytes(b'\x89PNG\r\n\x1a\n' + name.encode())
            (evidence / (name + '.txt')).write_text('Application ' + name)
            stages.append({'stage': name, 'evidence': {'screenshot': name + '.png', 'accessibility': name + '.txt',
                'screenshotSHA256': journey.sha256(evidence / (name + '.png')), 'accessibilitySHA256': journey.sha256(evidence / (name + '.txt'))}})
        stages[journey.STAGES.index('source-insert')]['clearRangeEnabled'] = False
        stages[-1]['movieSHA256'] = movie
        write('journey.json', {'schema': 'nexgenvideo/external-gui-journey/1', 'stages': stages, 'actions': [{'kind': 'click'}] * 40})
        (evidence / 'desktop.png').write_bytes(b'\x89PNG\r\n\x1a\ndesktop')
        write('runtime.json', {'schema': 'nexgenvideo/external-gui-runtime/1', 'githubActions': True, 'runnerEnvironment': 'self-hosted',
              'platform': 'darwin', 'architecture': 'arm64', 'osVersion': '27.0', 'osBuild': 'test', 'runnerName': 'test', 'jobUID': 501,
              'consoleUID': 501, 'aquaSession': True, 'developerSecurity': 'Developer mode is currently enabled.', 'xcode': 'Xcode 27.0',
              'desktopSHA256': journey.sha256(evidence / 'desktop.png')})
        write('summary.json', {'passedTests': 1, 'failedTests': 0, 'skippedTests': 0})
        files = {name: hashlib.sha256((repository / name).read_bytes()).hexdigest()
                 for name in [*('scripts/external-gui/' + name for name in journey.TEST_INPUTS), *journey.SHARED_INPUTS]}
        products = self.root / 'products'; (products / 'Debug/Tests.xctest').mkdir(parents=True)
        (products / 'Tests.xctestrun').write_bytes(plistlib.dumps({'Tests': {'TestHostPath': '__TESTROOT__/Debug',
                                                                            'TestBundlePath': '__TESTROOT__/Debug/Tests.xctest'}}))
        with tarfile.open(evidence / 'tests.tar.gz', 'w:gz') as archive:
            for path in sorted(products.rglob('*')):
                archive.add(path, path.relative_to(products).as_posix(), recursive=False)
        write('tests-input.json', {'schema': 'nexgenvideo/external-tests-input/1', 'sourceSHA': revision, 'testFiles': files,
              'architecture': 'arm64', 'deploymentTarget': '26.0', 'xcode': 'Xcode 27.0', 'runID': run_id, 'attempt': 1,
              'archiveSHA256': journey.sha256(evidence / 'tests.tar.gz'), 'productsSHA256': transport_fixture.test_bundle.products_sha256(products),
              'xctestrun': 'Tests.xctestrun'})
        write('tests-producer.json', {'schema': 'nexgenvideo/external-tests-producer/1', 'receiptSHA256': journey.sha256(evidence / 'tests-input.json'),
              'run': {'id': run_id, 'repository': {'full_name': 'iret77/nexgenvideo'}, 'head_sha': revision, 'event': 'workflow_dispatch',
                      'path': '.github/workflows/diagnostic-acceptance.yml'},
              'artifact': {'id': 7, 'name': 'external-gui-tests', 'expired': False, 'digest': 'sha256:' + '7' * 64,
                           'workflow_run': {'id': run_id, 'head_sha': revision}},
              'job': {'id': 8, 'run_id': run_id, 'head_sha': revision, 'run_attempt': 1, 'status': 'completed', 'conclusion': 'success',
                      'name': 'signed-journey / Build external UI tests', 'labels': ['macrunner']}})
        (evidence / 'test-bundle.sha256').write_text(journey.sha256(products / 'Tests.xctestrun'))
        receipt = journey.read_json(evidence / 'tests-input.json')
        write('identity.json', {'schema': 'nexgenvideo/external-gui-input/1', 'sourceSHA': source, 'testSourceSHA': revision,
              'testFiles': files, 'scale': '1', 'mode': 'dmg', 'dmgSHA256': dmg, 'runID': str(run_id), 'runAttempt': '1',
              'app': {'NGVSourceCommit': source, 'treeSHA256': app_tree},
              'testBundle': {key: receipt[key] for key in ('runID', 'attempt', 'archiveSHA256', 'productsSHA256', 'xctestrun', 'xcode')} | {
                  'receiptSHA256': journey.sha256(evidence / 'tests-input.json'), 'producerSHA256': journey.sha256(evidence / 'tests-producer.json')}})
        sample = {'sampleTimeSeconds': 1, 'dimensions': [320, 180], 'hasEffectiveCIColorSpace': True, 'commonRec709Available': True,
                  'effectiveCIColorSpace': 'HDTV'}
        write('native-color.json', {'schema': 'nexgenvideo/export-color-diagnostic/1', 'classification': 'native-decoder-color-observation-only',
              'readFailures': {}, 'commonRec709ComparisonAvailable': True, 'commonOutputColorSpace': 'kCGColorSpaceITUR_709',
              'nativeCommonRec709RGBMAE': 3, 'source': sample | {'filename': 'GUI acceptance source.mp4'},
              'export': sample | {'filename': 'user-export.mp4'}})
        (evidence / 'native-color-check').write_bytes(b'native executable')
        for name in ('source-frame.png', 'export-frame.png'):
            (evidence / name).write_bytes(name.encode())
        media = journey.sha256(project / 'media/source.mp4')
        write('result.json', {'schema': 'nexgenvideo/external-gui-result/1', 'completed': True, 'exitCode': 0, 'sourceSHA': source, 'mode': 'dmg',
              'dmgSHA256': dmg, **{key + 'SHA256': journey.sha256(evidence / (key + '.json')) for key in ('identity', 'runtime', 'journey')},
              'export': {'sha256': movie, 'sourceSHA256': media, 'sampleTimeSeconds': 1, 'meanAbsoluteChannelError': 3,
                         'maximumMeanAbsoluteChannelError': 15,
                         'colorComparison': {'reportSHA256': journey.sha256(evidence / 'native-color.json'), 'helperSHA256': files[journey.COLOR_HELPER],
                                             'executableSHA256': journey.sha256(evidence / 'native-color-check'), 'sourceSHA256': media, 'exportSHA256': movie},
                         'frames': {name: journey.sha256(evidence / name) for name in ('source-frame.png', 'export-frame.png')}}})
        archive = self.root / 'journey.zip'
        with zipfile.ZipFile(archive, 'w') as target:
            for path in sorted(evidence.rglob('*')):
                target.write(path, path.relative_to(evidence).as_posix())
        return archive

    def test_complete_journey_of_another_run_passes_the_unchanged_validator_and_stays_bound_to_the_image(self):
        journey = transport.journey
        repository, (source, checks, head), foreign = self.journey_repository()
        dmg, app_tree = 'd' * 64, 'e' * 64
        archive = self.complete_journey(repository, checks, source, 21, dmg, app_tree)
        digest = journey.sha256(archive)
        records = {'/actions/runs/21': {'id': 21, 'head_sha': checks, 'run_attempt': 1, 'path': '.github/workflows/diagnostic-acceptance.yml',
                       'event': 'workflow_dispatch', 'status': 'completed', 'actor': {'login': 'iret77'},
                       'repository': {'full_name': 'iret77/nexgenvideo'}},
                   '/actions/jobs/34': {'run_id': 21, 'head_sha': checks, 'run_attempt': 1, 'labels': ['macrunner'], 'status': 'completed',
                       'name': 'signed-journey / Normal app at 1 text size', 'conclusion': 'success'},
                   '/actions/artifacts/56': {'id': 56, 'name': 'external-gui-dmg-1-1', 'expired': False, 'digest': 'sha256:' + digest,
                       'size_in_bytes': archive.stat().st_size, 'workflow_run': {'id': 21, 'head_sha': checks}}}
        probe = {'streams': [{'codec_type': 'video', 'nb_frames': '120', 'r_frame_rate': '30/1', 'width': 320, 'height': 180}],
                 'format': {'duration': '4.000000'}}
        (self.root / 'work').mkdir()
        def prepare(name, **changed):
            arguments = dict(run_id=12, journey_run_id=21, app_tree_sha256=app_tree, job_id=34, artifact_id=56, artifact_sha256=digest,
                             source_sha=source, dmg_sha256=dmg, output=self.root / name) | changed
            with patch.dict(os.environ, GITHUB_ACTIONS='true', GITHUB_REPOSITORY='iret77/nexgenvideo', GITHUB_SHA=head,
                            GITHUB_OUTPUT=str(self.root / 'output')), \
                    patch.object(journey, 'REPOSITORY', repository), patch.object(tempfile, 'tempdir', str(self.root / 'work')), \
                    patch.object(transport_fixture.test_bundle, 'api', side_effect=records.__getitem__), \
                    patch.object(transport_fixture.test_bundle, 'download', side_effect=lambda item, path: shutil.copyfile(archive, path)), \
                    patch.object(journey, 'output', return_value=json.dumps(probe).encode()):
                transport_fixture.prepare(SimpleNamespace(**arguments))
        prepare('fixture')
        self.assertIn('"completed": true', (self.root / 'fixture/original-journey-validation.log').read_text())
        fixture = json.loads((self.root / 'fixture/fixture.json').read_text())
        self.assertEqual([fixture[key] for key in ('sourceSHA', 'journeySourceSHA', 'imageRunID', 'journeyRunID', 'appTreeSHA256')],
                         [source, checks, 12, 21, app_tree])
        for label, changed in [('image', {'dmg_sha256': 'c' * 64}), ('app', {'app_tree_sha256': 'c' * 64}),
                               ('unnamed app', {'app_tree_sha256': ''}), ('source', {'source_sha': checks}),
                               ('claimed as the image run', {'run_id': 21})]:
            with self.subTest(other=label), self.assertRaises(ValueError):
                prepare(label, **changed)
        records['/actions/runs/21']['head_sha'] = foreign
        with self.assertRaisesRegex(ValueError, 'outside the history'):
            prepare('foreign')

    def test_public_maximize_requires_measured_growth_restoration_and_independent_viewport(self):
        record = self.sequence()
        selected = transport.validate_geometry(self.root, record)
        self.assertEqual(selected['before']['viewport']['path'], 'w/0/1')
        self.assertGreater(selected['maximized']['preview']['frame'][2], selected['before']['preview']['frame'][2])
        phases = self.geometry_fixture()
        for pair in phases.values():
            for observation in pair:
                observation['nodes'][0]['label'] = 'A distinct accessibility label'
        self.write_geometry(phases)
        transport.validate_geometry(self.root, record)
        phases = self.geometry_fixture()
        for observation in phases['maximized']:
            for node in observation['nodes']:
                if node['path'] == 'w/0/1/0':
                    node['frame'] = [310, 45, 400, 400]
                if node['path'] in ('w/0/1/0/1', 'w/0/1/0/2'):
                    node['frame'][1] = 400
        self.write_geometry(phases)
        with self.assertRaisesRegex(ValueError, 'did not maximize'):
            transport.validate_geometry(self.root, record)
        phases = self.geometry_fixture()
        for observation in phases['restored']:
            for node in observation['nodes']:
                if node['path'] == 'w/0/1/0':
                    node['frame'] = [2, 42, 1020, 676]
        self.write_geometry(phases)
        with self.assertRaisesRegex(ValueError, 'did not restore'):
            transport.validate_geometry(self.root, record)

    def test_public_geometry_rejects_window_fallback_ambiguous_anchors_and_changed_root(self):
        record = self.sequence()
        for mutation in ('window', 'duplicate', 'root', 'modal', 'title'):
            phases = self.geometry_fixture()
            for observation in phases['maximized']:
                if mutation == 'window':
                    observation['selectedPreviewPath'] = 'w'
                elif mutation == 'duplicate':
                    duplicate = copy.deepcopy(next(node for node in observation['nodes'] if node['label'] == 'Film Preview'))
                    duplicate['path'] = 'w/0/1/0/3'; observation['nodes'].append(duplicate)
                elif mutation == 'root':
                    next(node for node in observation['nodes'] if node['path'] == 'w/0/1')['frame'][3] -= 1
                elif mutation == 'modal':
                    observation['modalCounts']['dialogs'] = 1
                else:
                    observation['nodes'][0]['title'] = 'Another actual document'
                    observation['nodes'][0]['label'] = 'NexGenVideo — External GUI'
            self.write_geometry(phases)
            with self.subTest(substitution=mutation), self.assertRaises(ValueError):
                transport.validate_geometry(self.root, record)

    def test_public_geometry_requires_stable_samples_real_menu_order_and_hidden_peer_panes(self):
        record = self.sequence()
        phases = self.geometry_fixture(); phases['maximized'][1]['time'] = phases['maximized'][0]['time'] + .49
        self.write_geometry(phases)
        with self.assertRaisesRegex(ValueError, 'temporally distinct'):
            transport.validate_geometry(self.root, record)
        phases = self.geometry_fixture()
        for observation in phases['maximized']:
            next(node for node in observation['nodes'] if node['label'] == 'Assets')['hittable'] = True
        self.write_geometry(phases)
        with self.assertRaisesRegex(ValueError, 'peer pane remains'):
            transport.validate_geometry(self.root, record)
        self.geometry_fixture()
        record['actions'][5]['target'] = 'another menu item'
        with self.assertRaisesRegex(ValueError, 'actions are missing'):
            transport.validate_geometry(self.root, record)
        for index in (0, 1):
            record = self.sequence(); del record['actions'][index]['time']
            with self.subTest(setupAction=record['actions'][index]['kind']), self.assertRaisesRegex(ValueError, 'lack timestamps'):
                transport.validate_geometry(self.root, record)


if __name__ == '__main__':
    unittest.main()
