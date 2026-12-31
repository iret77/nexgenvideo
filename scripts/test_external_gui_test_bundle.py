import base64
import copy
from contextlib import nullcontext
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tarfile
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).parent / 'external-gui'))
import acceptance as journey
import test_bundle as bundle
sys.path.pop(0)

PACK = json.loads((Path(__file__).resolve().parents[1] / 'plugins/musicvideo.json').read_text())
CONTRACT = journey.engine_contracts()[1]


class ExternalTestBundleTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.sha = 'a' * 40
        self.files = {'scripts/external-gui/test_bundle.py': 'b' * 64}
        self.run = {'id': 12, 'head_sha': self.sha, 'event': 'workflow_dispatch',
                    'path': '.github/workflows/ci-batch.yml', 'repository': {'full_name': bundle.REPOSITORY},
                    'status': 'completed', 'conclusion': 'failure'}
        self.artifact = {'id': 34, 'name': bundle.ARTIFACT, 'expired': False, 'digest': 'sha256:' + 'c' * 64,
                         'workflow_run': {'id': 12, 'head_sha': self.sha}}
        self.job = {'id': 56, 'name': 'external-gui-acceptance / Build external UI tests', 'run_id': 12,
                    'head_sha': self.sha, 'run_attempt': 1, 'status': 'completed', 'conclusion': 'success',
                    'labels': ['self-hosted', 'macrunner']}

    def source_identity_fixture(self, changed=(), ancestor=True, dirty=False, uncommitted=False):
        revision = 'c' * 40
        self.enterContext(patch.dict(os.environ, GITHUB_SHA=revision))
        payloads = {}
        for name in journey.TEST_INPUTS:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            content = name.encode()
            path.write_bytes(content + (b'dirty' if dirty else b''))
            relative = (journey.ROOT / name).relative_to(journey.REPOSITORY).as_posix()
            payloads[relative] = content
        for shared in journey.SHARED_INPUTS:
            payloads[shared] = (journey.REPOSITORY / shared).read_bytes()

        def output(arguments, **kwargs):
            if arguments[-1] == 'HEAD': return revision.encode()
            if 'status' in arguments: return b' M Package.swift' if uncommitted else b''
            if 'merge-base' in arguments:
                if not ancestor: raise subprocess.CalledProcessError(1, arguments)
                return b''
            if 'diff' in arguments: return '\0'.join(changed).encode()
            if 'show' in arguments:
                commit, relative = arguments[-1].split(':', 1)
                self.assertEqual(commit, revision)
                return payloads[relative]
            self.fail('Unexpected source identity command: ' + str(arguments))

        return revision, payloads, output

    def test_track_intake_ignores_only_the_scaffold_placeholder(self):
        self.assertEqual(journey.assigned_audio(['.gitkeep']), [])
        self.assertEqual(journey.assigned_audio(['.gitkeep', 'Song.wav']), ['Song.wav'])
        self.assertEqual(journey.assigned_audio(['.DS_Store']), ['.DS_Store'])

    def test_retained_product_accepts_committed_independent_harness(self):
        revision, payloads, output = self.source_identity_fixture(journey.SIGNED_JOURNEY_HARNESS_PATHS)
        with patch.object(journey, 'output', side_effect=output):
            actual, fingerprints = journey.test_source_identity(self.sha, input_root=self.root)
        self.assertEqual(actual, revision)
        self.assertEqual(fingerprints, {name: hashlib.sha256(value).hexdigest() for name, value in payloads.items()})

    def test_every_runtime_harness_must_be_the_clean_dispatched_commit(self):
        for source in ('product', 'harness'):
            for variant in ('clean', 'uncommitted', 'foreign'):
                revision, _, output = self.source_identity_fixture(
                    ['scripts/release_checkpoint.py'], uncommitted=variant == 'uncommitted')
                selected = self.sha if source == 'product' else revision
                with self.subTest(source=source, variant=variant), patch.object(journey, 'output', side_effect=output), \
                        patch.dict(os.environ, GITHUB_SHA='d' * 40 if variant == 'foreign' else revision):
                    if variant == 'clean':
                        self.assertEqual(journey.test_source_identity(selected, input_root=self.root)[0], revision)
                    else:
                        with self.assertRaisesRegex(ValueError, 'Dirty or foreign'):
                            journey.test_source_identity(selected, input_root=self.root)

    def test_retained_product_rejects_product_changes_and_unrelated_history(self):
        for path in ('Sources/NexGenVideo/App/NexGenVideoApp.swift', 'Package.resolved', 'scripts/bundle.sh',
                     'musicvideo/manifest.json', '.github/workflows/release.yml'):
            _, _, output = self.source_identity_fixture([path])
            with self.subTest(path=path), patch.object(journey, 'output', side_effect=output), self.assertRaises(ValueError):
                journey.test_source_identity(self.sha, input_root=self.root)
        _, _, output = self.source_identity_fixture(ancestor=False)
        with patch.object(journey, 'output', side_effect=output), self.assertRaises(subprocess.CalledProcessError):
            journey.test_source_identity(self.sha, input_root=self.root)

    def test_test_identity_rejects_uncommitted_harness_inputs(self):
        _, _, output = self.source_identity_fixture(dirty=True)
        with patch.object(journey, 'output', side_effect=output), self.assertRaises(ValueError):
            journey.test_source_identity(self.sha, input_root=self.root)
        _, payloads, output = self.source_identity_fixture()
        payloads[journey.COLOR_HELPER] = b'other committed color helper'
        with patch.object(journey, 'output', side_effect=output), self.assertRaises(ValueError):
            journey.test_source_identity(self.sha, input_root=self.root)

    def color_report(self):
        report = {'schema': 'nexgenvideo/export-color-diagnostic/1',
                  'classification': 'native-decoder-color-observation-only', 'readFailures': {},
                  'commonRec709ComparisonAvailable': True, 'commonOutputColorSpace': 'kCGColorSpaceITUR_709',
                  'nativeCommonRec709RGBMAE': 2.978622685185185, 'nativeUnmanagedRGBMAE': 15.078940972222222}
        for role, name, profile in [('source', 'GUI acceptance source.mp4', 'Composite NTSC'),
                                    ('export', 'user-export.mp4', 'HDTV')]:
            report[role] = {'filename': name, 'sampleTimeSeconds': 1, 'dimensions': [320, 180],
                            'hasEffectiveCIColorSpace': True, 'commonRec709Available': True,
                            'effectiveCIColorSpace': profile}
        return report

    def test_color_comparison_accepts_same_color_in_distinct_profiles(self):
        report = self.color_report()
        self.assertGreater(report['nativeUnmanagedRGBMAE'], 15)
        self.assertEqual(journey.color_error(report), 2.978622685185185)

    def test_color_comparison_rejects_unavailable_or_inconsistent_measurements(self):
        for key, value in [('commonRec709ComparisonAvailable', False), ('readFailures', {'source': 'missing'}),
                           ('commonOutputColorSpace', 'kCGColorSpaceSRGB'), ('schema', 'unbound'),
                           ('nativeCommonRec709RGBMAE', 15), ('nativeCommonRec709RGBMAE', -1),
                           ('nativeCommonRec709RGBMAE', float('nan')), ('nativeCommonRec709RGBMAE', float('inf')),
                           ('nativeCommonRec709RGBMAE', True)]:
            report = self.color_report()
            report[key] = value
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                journey.color_error(report)
        for role in ['source', 'export']:
            for key, value in [('sampleTimeSeconds', 0.5), ('sampleTimeSeconds', True), ('filename', 'other.mp4'),
                               ('dimensions', [1920, 1080]), ('hasEffectiveCIColorSpace', False),
                               ('commonRec709Available', False), ('effectiveCIColorSpace', '')]:
                report = self.color_report()
                report[role][key] = value
                with self.subTest(role=role, key=key), self.assertRaises(ValueError):
                    journey.color_error(report)

    def test_color_comparison_evidence_binds_helper_report_and_video_bytes(self):
        (self.root / 'GUI acceptance source.mp4').write_bytes(b'source')
        (self.root / 'user-export.mp4').write_bytes(b'export')
        (self.root / 'native-color-check').write_bytes(b'native executable')
        (self.root / 'native-color.json').write_text(json.dumps(self.color_report()))
        files = {journey.COLOR_HELPER: 'd' * 64}
        movie = {'sourceSHA256': journey.sha256(self.root / 'GUI acceptance source.mp4'),
                 'sha256': journey.sha256(self.root / 'user-export.mp4'), 'sampleTimeSeconds': 1,
                 'meanAbsoluteChannelError': 2.978622685185185, 'maximumMeanAbsoluteChannelError': 15}
        movie['colorComparison'] = {'sourceSHA256': movie['sourceSHA256'], 'exportSHA256': movie['sha256'],
                                    'helperSHA256': files[journey.COLOR_HELPER],
                                    'reportSHA256': journey.sha256(self.root / 'native-color.json'),
                                    'executableSHA256': journey.sha256(self.root / 'native-color-check')}
        journey.validate_color_evidence(self.root, movie, files)
        changed = copy.deepcopy(movie)
        changed['colorComparison'].pop('helperSHA256')
        with self.assertRaises(ValueError):
            journey.validate_color_evidence(self.root, changed, {})
        for key in movie['colorComparison']:
            changed = copy.deepcopy(movie)
            changed['colorComparison'][key] = 'e' * 64
            with self.subTest(key=key), self.assertRaises(ValueError):
                journey.validate_color_evidence(self.root, changed, files)
        for name in ['GUI acceptance source.mp4', 'user-export.mp4', 'native-color-check', 'native-color.json']:
            original = (self.root / name).read_bytes()
            (self.root / name).write_bytes(original + b'changed')
            with self.subTest(file=name), self.assertRaises(ValueError):
                journey.validate_color_evidence(self.root, movie, files)
            (self.root / name).write_bytes(original)

    def test_external_continuation_gates_mac_jobs_and_keeps_product_and_test_identity(self):
        workflow = (journey.REPOSITORY / '.github/workflows/external-gui-acceptance.yml').read_text()
        source, build = workflow.split('  test-build:\n', 1)
        binding = source.split('      - name: Bind the retained signed DMG and unchanged product inputs\n', 1)[1]
        self.assertIn("CANDIDATE_KIND: ${{ inputs.scenario == 'transport' && 'signed-transport' || 'signed-journey' }}", binding)
        self.assertIn('--candidate-kind "$CANDIDATE_KIND"', binding)
        self.assertIn('needs: cases', build)
        self.assertIn('if: inputs.product_source_sha != \'\'', source)
        self.assertIn('artifact.get(\'digest\') != \'sha256:\' + os.environ[\'ORIGINAL_DIGEST\']', workflow)
        self.assertIn('--dmg-sha256 "$EXPECTED_DMG_SHA256" --source-sha "$PRODUCT_SOURCE"', workflow)
        self.assertNotIn('bundle.sh', workflow)
        registered = (journey.REPOSITORY / '.github/workflows/diagnostic-acceptance.yml').read_text()
        entry = registered.split('  signed-journey:\n', 1)[1].split('\n  signed-transport:', 1)[0]
        for binding in ('needs: source', "if: inputs.candidate_kind == 'signed-journey'",
                        'uses: ./.github/workflows/external-gui-acceptance.yml', 'artifact_mode: dmg',
                        'runtime_run_id: ${{ inputs.run_id }}', 'product_source_sha: ${{ inputs.source_sha }}',
                        'runtime_artifact_id: ${{ inputs.artifact_id }}',
                        'runtime_artifact_sha256: ${{ inputs.artifact_sha256 }}',
                        'expected_dmg_sha256: ${{ inputs.expected_dmg_sha256 }}'):
            self.assertIn(binding, entry)

    def test_registered_continuation_can_produce_exact_ui_tests(self):
        run = {**self.run, 'path': '.github/workflows/diagnostic-acceptance.yml', 'event': 'workflow_dispatch'}
        bundle.require_origin(run, self.artifact, self.sha, 12)
        run['path'] = '.github/workflows/untrusted.yml'
        with self.assertRaises(ValueError):
            bundle.require_origin(run, self.artifact, self.sha, 12)
        revision, _, output = self.source_identity_fixture(['scripts/external-gui/test_bundle.py'])
        with patch.object(journey, 'output', side_effect=output):
            self.assertEqual(journey.test_source_identity(self.sha, input_root=self.root)[0], revision)

    def test_transport_input_guard_preserves_journey_and_requires_exact_complete_fixture(self):
        text = (journey.REPOSITORY / '.github/workflows/external-gui-acceptance.yml').read_text()
        step = text.split('      - name: Select independent user journeys\n', 1)[1].split('      - name:', 1)[0]
        code = step.split("          python3 - <<'PY'\n", 1)[1].split('          PY', 1)[0]
        code = '\n'.join(line[10:] for line in code.splitlines())
        defaults = {'INTERFACE_SCALE': 'all', 'ARTIFACT_MODE': 'app', 'EXPECTED_DMG_SHA256': '',
                    'TEST_BUNDLE_RUN_ID': '', 'TEST_BUNDLE_ARTIFACT_ID': '', 'TEST_BUNDLE_ARTIFACT_SHA256': '',
                    'RETAINED_SOURCE': '', 'RETAINED_RUN': '',
                    'RETAINED_ARTIFACT': '', 'RETAINED_DIGEST': '', 'SCENARIO': 'journey',
                    'VERIFIED_PR_RUN': '', 'FIXTURE_ARTIFACT': '', 'FIXTURE_SHA': ''}
        signed = {'ARTIFACT_MODE': 'dmg', 'EXPECTED_DMG_SHA256': '1' * 64,
                  'RETAINED_SOURCE': self.sha, 'RETAINED_RUN': '12', 'RETAINED_ARTIFACT': '34', 'RETAINED_DIGEST': '2' * 64}
        transport = signed | {'SCENARIO': 'transport', 'INTERFACE_SCALE': '1.5',
                              'VERIFIED_PR_RUN': '56', 'FIXTURE_ARTIFACT': '78', 'FIXTURE_SHA': '3' * 64}
        output = self.root / 'guard-output'
        for values, expected in [({}, ['1', '1.25', '1.5']), (signed, ['1', '1.25', '1.5']), (transport, ['1.5'])]:
            output.write_text('')
            result = subprocess.run([sys.executable, '-c', code], capture_output=True,
                                    env=os.environ | defaults | values | {'GITHUB_OUTPUT': str(output)})
            self.assertEqual(result.returncode, 0, result.stderr.decode())
            self.assertEqual(json.loads(output.read_text().removeprefix('scales=')), expected)
        invalid = [transport | {key: ''} for key in ('EXPECTED_DMG_SHA256', 'RETAINED_SOURCE', 'RETAINED_RUN',
                   'RETAINED_ARTIFACT', 'RETAINED_DIGEST', 'VERIFIED_PR_RUN', 'FIXTURE_ARTIFACT', 'FIXTURE_SHA')]
        invalid += [transport | {'INTERFACE_SCALE': scale} for scale in ('all', '1', '1.25')]
        invalid += [transport | {key: value} for key, value in [('ARTIFACT_MODE', 'app'), ('SCENARIO', 'other'),
                    ('VERIFIED_PR_RUN', '0'), ('FIXTURE_ARTIFACT', '-1'), ('FIXTURE_SHA', 'invalid')]]
        invalid += [signed | {key: '1'} for key in ('FIXTURE_ARTIFACT', 'FIXTURE_SHA')]
        invalid += [{'TEST_BUNDLE_ARTIFACT_ID': '34'}, {'TEST_BUNDLE_ARTIFACT_SHA256': 'a' * 64},
                    {'TEST_BUNDLE_RUN_ID': '12', 'TEST_BUNDLE_ARTIFACT_ID': '34'},
                    {'TEST_BUNDLE_RUN_ID': '12', 'TEST_BUNDLE_ARTIFACT_ID': '0', 'TEST_BUNDLE_ARTIFACT_SHA256': 'a' * 64},
                    {'TEST_BUNDLE_RUN_ID': '12', 'TEST_BUNDLE_ARTIFACT_ID': '34', 'TEST_BUNDLE_ARTIFACT_SHA256': 'invalid'}]
        for values in invalid:
            output.write_text('')
            result = subprocess.run([sys.executable, '-c', code], capture_output=True,
                                    env=os.environ | defaults | values | {'GITHUB_OUTPUT': str(output)})
            with self.subTest(invalid=values):
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(output.read_text(), '')

    def test_independent_runner_rejects_the_observed_file_access_sandbox(self):
        products = self.root / 'Products'
        (products / 'Debug/UITests-Runner.app').mkdir(parents=True)
        entitlements = {'com.apple.security.app-sandbox': True, 'com.apple.security.network.client': True}
        with patch.object(journey, 'output', return_value=plistlib.dumps(entitlements)), self.assertRaises(ValueError):
            bundle.require_runner_access(products, self.root / 'build.log')
        self.assertIn(plistlib.dumps(entitlements), (self.root / 'build.log').read_bytes())

    def test_independent_runner_preserves_its_automation_entitlements(self):
        products = self.root / 'Products'
        (products / 'Debug/UITests-Runner.app').mkdir(parents=True)
        entitlements = {'com.apple.security.get-task-allow': True, 'com.apple.security.network.client': True}
        raw = plistlib.dumps(entitlements)
        for record in (raw, plistlib.dumps({**entitlements, 'com.apple.security.app-sandbox': False}), b''):
            with self.subTest(record=record), patch.object(journey, 'output', return_value=record) as inspect:
                bundle.require_runner_access(products, self.root / 'build.log')
            self.assertEqual(inspect.call_args.args[0][:4], ['codesign', '-d', '--entitlements', ':-'])
        self.assertIn(raw, (self.root / 'build.log').read_bytes())

    def archive(self, entries):
        archive = self.root / 'tests.tar.gz'
        with tarfile.open(archive, 'w:gz') as handle:
            for name, kind, content in entries:
                entry = tarfile.TarInfo(name)
                entry.mode = 0o755 if kind == 'directory' else 0o644
                if kind == 'file':
                    entry.size = len(content)
                    handle.addfile(entry, io.BytesIO(content))
                else:
                    entry.type = {'symlink': tarfile.SYMTYPE, 'hardlink': tarfile.LNKTYPE,
                                  'directory': tarfile.DIRTYPE}[kind]
                    entry.linkname = content
                    handle.addfile(entry)
        return archive

    def test_original_failed_journey_can_reuse_its_successful_build(self):
        bundle.require_origin(self.run, self.artifact, self.sha, 12)
        bundle.require_job(self.job, 12, self.sha, 1)
        for target, key, value in ((self.run, 'head_sha', 'd' * 40),
                                   (self.run, 'path', '.github/workflows/untrusted.yml'),
                                   (self.artifact, 'expired', True), (self.artifact, 'digest', 'unbound'),
                                   (self.artifact, 'id', 0)):
            changed_run, changed_artifact = copy.deepcopy(self.run), copy.deepcopy(self.artifact)
            (changed_run if target is self.run else changed_artifact)[key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                bundle.require_origin(changed_run, changed_artifact, self.sha, 12)
        for key, value in (('conclusion', 'failure'), ('run_attempt', 2), ('head_sha', 'd' * 40),
                           ('labels', ['macos-26']), ('status', 'in_progress')):
            with self.subTest(key=key), self.assertRaises(ValueError):
                bundle.require_job({**self.job, key: value}, 12, self.sha, 1)

    def test_products_relocate_with_internal_framework_symlinks_and_modes(self):
        archive = self.archive([('Framework/Versions/A/binary', 'file', b'original'),
                                ('Framework/Versions/Current', 'symlink', 'A'),
                                ('Framework/binary', 'symlink', 'Versions/Current/binary')])
        target = self.root / 'Products'
        bundle.unpack_products(archive, target)
        self.assertEqual((target / 'Framework/binary').read_bytes(), b'original')
        before = bundle.products_sha256(target)
        path = target / 'Framework/Versions/A/binary'
        os.utime(path, (0, 0))
        self.assertEqual(before, bundle.products_sha256(target))
        path.chmod(0o755)
        self.assertNotEqual(before, bundle.products_sha256(target))

    def test_product_hash_ignores_only_platform_dependent_symlink_modes(self):
        target = self.root / 'Products'
        target.mkdir()
        (target / 'binary').write_bytes(b'original')
        (target / 'link').symlink_to('binary')
        expected = bundle.products_sha256(target)
        original_lstat = Path.lstat

        def mac_lstat(path):
            value = original_lstat(path)
            if path.name == 'link':
                return os.stat_result((value.st_mode & ~0o777 | 0o755, *value[1:]))
            return value

        with patch.object(Path, 'lstat', mac_lstat):
            self.assertEqual(expected, bundle.products_sha256(target))
        (target / 'link').unlink()
        (target / 'other').write_bytes(b'original')
        (target / 'link').symlink_to('other')
        self.assertNotEqual(expected, bundle.products_sha256(target))

    def test_archive_rejects_traversal_links_duplicates_and_special_members(self):
        cases = [ [('..' + '/escape', 'file', b'x')], [('/absolute', 'file', b'x')],
                  [('link', 'symlink', '../outside')], [('link', 'symlink', '/outside')],
                  [('file', 'file', b'x'), ('file', 'file', b'y')],
                  [('link', 'symlink', 'inside'), ('link/file', 'file', b'x')],
                  [('Link', 'symlink', 'inside'), ('link/file', 'file', b'x')],
                  [('Folder', 'directory', ''), ('folder', 'directory', '')],
                  [('caf\u00e9', 'file', b'x'), ('cafe\u0301', 'file', b'y')],
                  [('link', 'hardlink', 'file')] ]
        for index, entries in enumerate(cases):
            with self.subTest(entries=entries), self.assertRaises(ValueError):
                bundle.unpack_products(self.archive(entries), self.root / str(index))

    def test_staged_source_drift_fails_before_any_build_command(self):
        args = SimpleNamespace(destination=str(self.root / 'build-output'))
        with patch.dict(os.environ, {'GITHUB_ACTIONS': 'true', 'GITHUB_SHA': self.sha}), \
                patch.object(journey, 'test_source_identity', side_effect=[(self.sha, self.files),
                                                                         ValueError('staged source drift')]) as identity, \
                patch.object(journey, 'command') as command:
            with self.assertRaisesRegex(ValueError, 'staged source drift'):
                bundle.build(args)
            self.assertEqual(identity.call_count, 2)
            self.assertIn('input_root', identity.call_args.kwargs)
            command.assert_not_called()

    def test_zip_transfer_rejects_duplicate_unknown_and_symlink_members(self):
        for index, case in enumerate(('extra', 'duplicate', 'symlink')):
            archive = self.root / f'{case}.zip'
            with zipfile.ZipFile(archive, 'w') as handle:
                handle.writestr('tests.tar.gz', b'archive')
                if case == 'symlink':
                    entry = zipfile.ZipInfo('tests-input.json')
                    entry.external_attr = 0o120777 << 16
                    handle.writestr(entry, b'outside')
                else:
                    handle.writestr('tests-input.json', b'{}')
                    handle.writestr('tests-input.json' if case == 'duplicate' else 'outside', b'x')
            destination = self.root / f'zip-{index}'
            destination.mkdir()
            with self.subTest(case=case), self.assertRaises(ValueError):
                bundle.unpack_transfer(archive, destination)

    def test_relative_testroot_and_testhost_are_required(self):
        products = self.root / 'Products'
        test = products / 'Runner.app/Contents/PlugIns/Test.xctest'
        test.mkdir(parents=True)
        path = products / 'Tests.xctestrun'
        entry = {'TestHostPath': '__TESTROOT__/Runner.app',
                 'TestBundlePath': '__TESTHOST__/Contents/PlugIns/Test.xctest'}
        path.write_bytes(plistlib.dumps({'Test': entry}))
        bundle.check_test_paths(path, products)
        for invalid in ('/old/build/Test.xctest', '__TESTROOT__/../outside', '__TESTROOT__/missing'):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                path.write_bytes(plistlib.dumps({'Test': {**entry, 'TestBundlePath': invalid}}))
                bundle.check_test_paths(path, products)

    def isolated_invocation_fixture(self, root, modern):
        products = root / 'Products'
        test = products / 'Runner.app/Contents/PlugIns/NexGenVideoExternalUITests.xctest'
        test.mkdir(parents=True)
        path = products / 'Tests.xctestrun'
        entry = {'TestHostPath': '__TESTROOT__/Runner.app',
                 'TestBundlePath': '__TESTHOST__/Contents/PlugIns/NexGenVideoExternalUITests.xctest',
                 'OnlyTestIdentifiers': ['UserJourneyTests/testGenericEditingThroughInstalledApp'],
                 'EnvironmentVariables': {'EXISTING': 'original'},
                 'TestingEnvironmentVariables': {'DYLD_LIBRARY_PATH': '__TESTROOT__/Frameworks'},
                 'UITargetAppEnvironmentVariables': {'LANG': 'en_US.UTF-8'}}
        data = {'TestConfigurations': [{'TestTargets': [entry]}], '__xctestrun_metadata__': {'FormatVersion': 2}} if modern else {'External': entry}
        path.write_bytes(plistlib.dumps(data))
        evidence = root / 'evidence'
        evidence.mkdir()
        return path, {'productsSHA256': bundle.products_sha256(products)}, evidence, data

    def test_isolated_xctestrun_preserves_original_products_loader_and_test_selection(self):
        for modern in (False, True):
            with self.subTest(modern=modern):
                path, receipt, evidence, original = self.isolated_invocation_fixture(self.root / str(modern), modern)
                home = evidence.parent / 'home'
                with bundle.isolated_invocation(path, receipt, home, evidence) as invocation:
                    self.assertNotEqual(path, invocation)
                    actual = plistlib.loads(invocation.read_bytes())
                    target = actual['TestConfigurations'][0]['TestTargets'][0] if modern else actual['External']
                    expected = original['TestConfigurations'][0]['TestTargets'][0] if modern else original['External']
                    for key in ('EnvironmentVariables', 'TestingEnvironmentVariables', 'UITargetAppEnvironmentVariables'):
                        self.assertEqual(target[key], {**expected[key], 'HOME': str(home), 'CFFIXED_USER_HOME': str(home)})
                        target[key] = expected[key]
                    self.assertEqual(actual, original)
                self.assertEqual(bundle.products_sha256(path.parent), receipt['productsSHA256'])
                proof = journey.read_json(evidence / 'test-home-invocation.json')
                self.assertTrue(proof['originalProductsUnchangedAfterExecution'])
                self.assertEqual(journey.sha256(evidence / 'isolated-home.xctestrun'), proof['invocationSHA256'])

    def test_isolated_invocation_retains_description_after_original_test_failure(self):
        path, receipt, evidence, _ = self.isolated_invocation_fixture(self.root, True)
        with self.assertRaisesRegex(RuntimeError, 'original test failure'):
            with bundle.isolated_invocation(path, receipt, self.root / 'home', evidence):
                raise RuntimeError('original test failure')
        self.assertTrue((evidence / 'isolated-home.xctestrun').is_file())
        self.assertEqual(bundle.products_sha256(path.parent), receipt['productsSHA256'])

    def test_isolated_invocation_rejects_changed_original_test_products(self):
        path, receipt, evidence, _ = self.isolated_invocation_fixture(self.root, False)
        with self.assertRaisesRegex(ValueError, 'Original UI test products changed'):
            with bundle.isolated_invocation(path, receipt, self.root / 'home', evidence):
                path.write_bytes(b'changed original')
        self.assertFalse(journey.read_json(evidence / 'test-home-invocation.json')['originalProductsUnchangedAfterExecution'])

    def test_receipt_requires_exact_source_inputs_archive_and_original_job(self):
        archive = self.archive([('binary', 'file', b'original')])
        receipt = {'schema': 'nexgenvideo/external-tests-input/1', 'sourceSHA': self.sha,
                   'testFiles': self.files, 'architecture': 'arm64', 'deploymentTarget': '26.0',
                   'xcode': 'Xcode 27\nBuild version 18A123', 'runID': 12, 'attempt': 1,
                   'archiveSHA256': journey.sha256(archive), 'productsSHA256': 'f' * 64,
                   'xctestrun': 'Tests.xctestrun'}
        journey.write_json(self.root / 'tests-input.json', receipt)
        producer = {'schema': 'nexgenvideo/external-tests-producer/1', 'run': self.run,
                    'artifact': self.artifact, 'job': self.job,
                    'receiptSHA256': journey.sha256(self.root / 'tests-input.json')}
        journey.write_json(self.root / 'tests-producer.json', producer)
        bundle.verify_input(self.root, self.sha, self.files)
        for key, value in (('sourceSHA', 'd' * 40), ('testFiles', {}), ('architecture', 'x86_64'),
                           ('deploymentTarget', '27.0'), ('archiveSHA256', 'z' * 64)):
            with self.subTest(key=key), self.assertRaises(ValueError):
                bundle.require_receipt({**receipt, key: value}, self.sha, self.files)
        archive.write_bytes(b'substituted')
        with self.assertRaises(ValueError):
            bundle.verify_input(self.root, self.sha, self.files)

    def test_posthoc_validation_rejects_wrong_runtime_even_with_fresh_record_hashes(self):
        screenshot = self.root / 'desktop.png'
        screenshot.write_bytes(b'\x89PNG\r\n\x1a\noriginal')
        runtime = {'schema': 'nexgenvideo/external-gui-runtime/1', 'githubActions': True,
                   'runnerEnvironment': 'self-hosted', 'platform': 'darwin', 'architecture': 'arm64',
                   'osVersion': '27.0.1', 'osBuild': '27A-test', 'runnerName': 'macrunner-test', 'jobUID': 501, 'consoleUID': 501, 'aquaSession': True,
                   'developerSecurity': 'Developer mode is currently enabled.', 'xcode': 'Xcode 27.0',
                   'desktopSHA256': journey.sha256(screenshot)}
        journey.write_json(self.root / 'runtime.json', runtime)
        journey.validate_runtime(self.root)
        journey.write_json(self.root / 'runtime.json', {**runtime, 'osVersion': '26.6.2'})
        journey.validate_runtime(self.root)
        for key, value in (('osVersion', '25.7.2'), ('osVersion', ''), ('osVersion', None),
                           ('osVersion', 'invalid.0'), ('githubActions', False), ('osBuild', ''), ('runnerName', ''), ('architecture', 'x86_64'), ('consoleUID', 0),
                           ('aquaSession', False), ('runnerEnvironment', 'github-hosted')):
            with self.subTest(key=key), self.assertRaises(ValueError):
                journey.write_json(self.root / 'runtime.json', {**runtime, key: value})
                journey.validate_runtime(self.root)

    def test_posthoc_app_binding_rejects_substitution_and_wrong_scale_or_mode(self):
        receipt = {'schema': 'nexgenvideo/workspace-ui-input/1', 'sourceSHA': self.sha,
                   'appTreeSHA256': 'c' * 64}
        journey.write_json(self.root / 'runtime-input.json', receipt)
        identity = {'schema': 'nexgenvideo/external-gui-input/1', 'mode': 'app-artifact', 'scale': '1.5',
                    'app': {'NGVSourceCommit': self.sha, 'treeSHA256': 'c' * 64}}
        result = {'mode': 'app-artifact'}
        journey.validate_app_identity(self.root, result, identity, self.sha, '1.5', None)
        mutations = [('mode', 'dmg'), ('scale', '1'), ('schema', 'unknown'),
                     ('app', {**identity['app'], 'NGVSourceCommit': 'd' * 40}),
                     ('app', {**identity['app'], 'treeSHA256': 'd' * 64})]
        for key, value in mutations:
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                journey.validate_app_identity(self.root, result, {**identity, key: value}, self.sha, '1.5', None)
        for key, value in (('schema', 'unknown'), ('sourceSHA', 'd' * 40), ('appTreeSHA256', 'd' * 64)):
            journey.write_json(self.root / 'runtime-input.json', {**receipt, key: value})
            with self.subTest(receipt_key=key), self.assertRaises(ValueError):
                journey.validate_app_identity(self.root, result, identity, self.sha, '1.5', None)
        dmg = 'e' * 64
        identity.update(mode='dmg', dmgSHA256=dmg)
        result.update(mode='dmg', dmgSHA256=dmg)
        journey.validate_app_identity(self.root, result, identity, self.sha, '1.5', dmg)
        for changed_result, changed_identity, expected in (
                ({**result, 'mode': 'app-artifact'}, identity, dmg),
                (result, {**identity, 'app': {**identity['app'], 'NGVSourceCommit': 'd' * 40}}, dmg),
                (result, identity, 'f' * 64)):
            with self.subTest(expected=expected, identity=changed_identity), self.assertRaises(ValueError):
                journey.validate_app_identity(self.root, changed_result, changed_identity, self.sha, '1.5', expected)


    def external_home_result(self, home, runner):
        evidence = self.root / 'runner-home-evidence'
        evidence.mkdir(exist_ok=True)
        journey.write_json(evidence / 'runner-home.json', runner)
        with patch.object(journey, 'isolated_environment', return_value={'HOME': str(home)}), \
                patch.object(bundle, 'isolated_invocation', return_value=nullcontext(self.root / 'Tests.xctestrun')), \
                patch.object(journey, 'command', return_value=0):
            return journey.run_external_test(self.root / 'Tests.xctestrun', {}, home, evidence,
                                             'testGenericEditingThroughInstalledApp')

    def test_external_runner_home_accepts_aliases_of_owned_directory(self):
        home = self.root / 'owned-home'
        home.mkdir()
        alias = self.root / 'canonical-alias'
        alias.symlink_to(home, target_is_directory=True)
        self.assertEqual(self.external_home_result(home, {
            'HOME': str(alias), 'CFFIXED_USER_HOME': str(home), 'foundationHome': str(alias)}), 0)

    def test_external_runner_home_rejects_other_directory_for_each_field(self):
        home, other = self.root / 'owned-home', self.root / 'other-home'
        home.mkdir(); other.mkdir()
        expected = {key: str(home) for key in ('HOME', 'CFFIXED_USER_HOME', 'foundationHome')}
        for key in expected:
            with self.subTest(field=key), self.assertRaisesRegex(ValueError, 'runner home differs'):
                self.external_home_result(home, {**expected, key: str(other)})

    def test_external_runner_home_rejects_malformed_or_missing_identity(self):
        home = self.root / 'owned-home'
        home.mkdir()
        expected = {key: str(home) for key in ('HOME', 'CFFIXED_USER_HOME', 'foundationHome')}
        regular = self.root / 'regular-file'
        regular.write_text('not a home')
        for runner in ({}, [], {**expected, 'extra': str(home)},
                       {**expected, 'HOME': 'owned-home'}, {**expected, 'HOME': False},
                       {**expected, 'HOME': str(self.root / 'missing')},
                       {**expected, 'foundationHome': str(regular)},
                       {key: value for key, value in expected.items() if key != 'CFFIXED_USER_HOME'}):
            with self.subTest(runner=runner), self.assertRaisesRegex(ValueError, 'runner home differs'):
                self.external_home_result(home, runner)

    def compiled_client_fixture(self):
        """A client built by an ancestor whose test and build inputs equal the current ones."""
        current = 'd' * 40
        workflow, action = '.github/workflows/external-gui-acceptance.yml', '.github/actions/setup-xcode-27/action.yml'
        inputs = {'scripts/external-gui/' + name for name in journey.TEST_INPUTS} | set(journey.SHARED_INPUTS)
        consumer = {name: (journey.REPOSITORY / name).read_bytes() for name in sorted(inputs | {workflow, action})}
        original = dict(consumer)
        files = {name: hashlib.sha256(consumer[name]).hexdigest() for name in sorted(inputs)}
        xctestrun = plistlib.dumps({'Test': {'TestHostPath': '__TESTROOT__/Runner.app',
            'TestBundlePath': '__TESTHOST__/Contents/PlugIns/Test.xctest'}})
        entries = [('Runner.app/Contents/PlugIns/Test.xctest/binary', 'file', b'original native client'),
                   ('Tests.xctestrun', 'file', xctestrun)]
        archive = self.archive(entries)
        products = self.root / 'original-products'
        for name, _, content in entries:
            path = products / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content)
        receipt = {'schema': 'nexgenvideo/external-tests-input/1', 'sourceSHA': self.sha,
            'testFiles': files, 'architecture': 'arm64', 'deploymentTarget': '26.0',
            'xcode': 'Xcode 27.2\nBuild version 27B52', 'runID': 12, 'attempt': 1,
            'archiveSHA256': journey.sha256(archive), 'productsSHA256': bundle.products_sha256(products),
            'xctestrun': 'Tests.xctestrun'}
        raw_receipt = (json.dumps(receipt, indent=2) + '\n').encode()
        transfer = self.root / 'transfer.zip'
        with zipfile.ZipFile(transfer, 'w') as handle:
            handle.write(archive, 'tests.tar.gz')
            handle.writestr('tests-input.json', raw_receipt)
        artifact = self.artifact | {'digest': 'sha256:' + journey.sha256(transfer)}
        comparison = {'base_commit': {'sha': self.sha}, 'merge_base_commit': {'sha': self.sha},
            'status': 'ahead', 'total_commits': 2, 'commits': [{'sha': 'c' * 40}, {'sha': current}],
            'files': [{'filename': 'Sources/NexGenVideo/App/Added.swift', 'status': 'added'},
                      {'filename': 'Sources/NexGenVideo/App/Changed.swift', 'status': 'modified'},
                      {'filename': 'Sources/NexGenVideo/App/Removed.swift', 'status': 'removed'}]}
        history = {'head': current, 'merge_base': self.sha, 'commits': [current, 'c' * 40],
                   'files': [('A', 'Sources/NexGenVideo/App/Added.swift'), ('M', 'Sources/NexGenVideo/App/Changed.swift'),
                             ('D', 'Sources/NexGenVideo/App/Removed.swift')]}

        def git_output(arguments, **kwargs):
            if arguments == ['xcodebuild', '-version']: return receipt['xcode'].encode()
            if arguments[-2:] == ['rev-parse', 'HEAD']: return history['head'].encode()
            if 'merge-base' in arguments: return history['merge_base'].encode()
            if 'rev-list' in arguments: return '\n'.join(history['commits']).encode()
            if 'diff' in arguments: return ''.join(status + '\0' + name + '\0' for status, name in history['files']).encode()
            if 'show' in arguments:
                commit, name = arguments[-1].split(':', 1)
                self.assertIn(commit, (current, self.sha))
                return (consumer if commit == current else original)[name]
            self.fail('Unexpected compiled-client command: ' + str(arguments))

        def api(route):
            if route == '/actions/runs/12': return copy.deepcopy(self.run)
            if route == '/actions/artifacts/34': return copy.deepcopy(artifact)
            if route.startswith('/contents/'):
                name, ref = route.removeprefix('/contents/').split('?ref=')
                self.assertEqual(ref, self.sha)
                return {'type': 'file', 'encoding': 'base64', 'content': base64.b64encode(original[name]).decode()}
            if route == '/compare/' + self.sha + '...' + current: return copy.deepcopy(comparison)
            self.fail('Unexpected compiled-client API route: ' + route)

        def download(item, destination):
            self.assertEqual(item, artifact)
            destination.write_bytes(transfer.read_bytes())

        return SimpleNamespace(current=current, files=files, original=original, consumer=consumer, workflow=workflow,
            action=action, receipt=receipt, raw_receipt=raw_receipt, artifact=artifact, comparison=comparison,
            history=history, git_output=git_output, api=api, download=download,
            destination=self.root / 'resolved', archive=archive)

    def resolve_compiled_fixture(self, fixture, *, artifact_id=34, digest=None):
        if digest is None: digest = fixture.artifact['digest'].removeprefix('sha256:')
        with patch.dict(os.environ, {'GITHUB_SHA': fixture.current, 'GITHUB_RUN_ID': '78',
                                    'GITHUB_OUTPUT': str(self.root / 'output')}), \
                patch.object(journey, 'test_source_identity', return_value=(fixture.current, fixture.files)), \
                patch.object(journey, 'output', side_effect=fixture.git_output), \
                patch.object(bundle, 'api', side_effect=fixture.api), \
                patch.object(bundle, 'items', side_effect=lambda route, key: [fixture.artifact] if key == 'artifacts' else [self.job]), \
                patch.object(bundle, 'download', side_effect=fixture.download):
            bundle.resolve(SimpleNamespace(run_id=12, artifact_id=artifact_id, artifact_sha256=digest,
                                           destination=str(fixture.destination)))

    def assert_compiled_guard_rejects(self, fixture, reason):
        with patch.object(journey, 'output', side_effect=fixture.git_output), self.assertRaisesRegex(ValueError, reason):
            bundle._compiled_compatibility(self.sha, fixture.files, fixture.current, fixture.files,
                                           fixture.original, fixture.comparison)

    def test_resolve_rejects_invalid_historical_receipt_before_source_requests(self):
        fixture = self.compiled_client_fixture()
        invalid = [fixture.receipt | {key: value} for key, value in (
            ('sourceSHA', 'f' * 40), ('runID', 13), ('attempt', 0), ('archiveSHA256', 'invalid'),
            ('testFiles', None), ('testFiles', {}), ('testFiles', []),
            ('testFiles', fixture.files | {'../outside': 'a' * 64}),
            ('testFiles', fixture.files | {'scripts/external-gui/test_bundle.py': 'invalid'}),
            ('testFiles', {name: value for name, value in fixture.files.items()
                           if name != 'scripts/external-gui/project.yml'}))]
        for index, receipt in enumerate(invalid):
            requests = []
            original_api = fixture.api
            def api(route):
                requests.append(route)
                return original_api(route)
            case = SimpleNamespace(**(vars(fixture) | {'api': api, 'destination': self.root / ('invalid-' + str(index))}))
            with self.subTest(index=index), patch.object(journey, 'read_json', return_value=receipt), self.assertRaises(ValueError):
                self.resolve_compiled_fixture(case)
            self.assertFalse(any(route.startswith('/contents/') for route in requests))

    def test_current_client_resolver_preserves_every_current_source_fingerprint_and_product(self):
        fixture = self.compiled_client_fixture()
        self.assertEqual(set(fixture.files), {'scripts/external-gui/' + name for name in journey.TEST_INPUTS}
                         | set(journey.SHARED_INPUTS))
        self.assertEqual(fixture.files['scripts/isolated_test_home.py'],
                         journey.sha256(journey.REPOSITORY / 'scripts/isolated_test_home.py'))
        receipt = fixture.receipt | {'sourceSHA': fixture.current, 'testFiles': fixture.files}
        raw = (json.dumps(receipt, indent=2) + '\n').encode()
        transfer = self.root / 'current-transfer.zip'
        with zipfile.ZipFile(transfer, 'w') as archive:
            archive.write(fixture.archive, 'tests.tar.gz')
            archive.writestr('tests-input.json', raw)
        run = self.run | {'head_sha': fixture.current}
        artifact = fixture.artifact | {'digest': 'sha256:' + journey.sha256(transfer),
                                      'workflow_run': {'id': 12, 'head_sha': fixture.current}}
        job = self.job | {'head_sha': fixture.current}
        responses = {'/actions/runs/12': run, '/actions/artifacts/34': artifact}
        with patch.dict(os.environ, {'GITHUB_SHA': fixture.current, 'GITHUB_RUN_ID': '78',
                                    'GITHUB_OUTPUT': str(self.root / 'output')}), \
                patch.object(journey, 'test_source_identity', return_value=(fixture.current, fixture.files)), \
                patch.object(bundle, 'api', side_effect=lambda route: responses[route]), \
                patch.object(bundle, 'items', return_value=[job]), \
                patch.object(bundle, 'download', side_effect=lambda item, path: path.write_bytes(transfer.read_bytes())):
            bundle.resolve(SimpleNamespace(run_id=12, artifact_id=34,
                artifact_sha256=artifact['digest'].removeprefix('sha256:'), destination=str(fixture.destination)))
        self.assertEqual((fixture.destination / 'tests-input.json').read_bytes(), raw)
        self.assertEqual((fixture.destination / 'tests.tar.gz').read_bytes(), fixture.archive.read_bytes())
        producer = journey.read_json(fixture.destination / 'tests-producer.json')
        self.assertNotIn('compiledCompatibility', producer)
        self.assertEqual(producer['run'], run)
        self.assertEqual(producer['job'], job)
        self.assertEqual(bundle.verify_input(fixture.destination, fixture.current, fixture.files), receipt)
        xctestrun, actual = bundle.consume(fixture.destination, self.root / 'current-products', fixture.current, fixture.files)
        self.assertEqual(actual, receipt)
        self.assertEqual(bundle.products_sha256(xctestrun.parent), receipt['productsSHA256'])
        with self.assertRaises(ValueError):
            bundle.verify_input(fixture.destination, fixture.current,
                                fixture.files | {'scripts/isolated_test_home.py': '0' * 64})

    def test_compiled_client_reuse_preserves_original_receipt_products_and_producer(self):
        fixture = self.compiled_client_fixture()
        self.resolve_compiled_fixture(fixture)
        self.assertEqual((fixture.destination / 'tests-input.json').read_bytes(), fixture.raw_receipt)
        producer = journey.read_json(fixture.destination / 'tests-producer.json')
        proof = producer['compiledCompatibility']
        self.assertEqual(proof['producerSourceSHA'], self.sha)
        self.assertEqual(proof['consumerSourceSHA'], fixture.current)
        self.assertEqual(proof['producerFiles'], fixture.files)
        self.assertEqual(proof['consumerFiles'], fixture.files)
        self.assertEqual(producer['run'], self.run)
        self.assertEqual(producer['job'], self.job)
        with patch.object(journey, 'output', side_effect=fixture.git_output):
            xctestrun, receipt = bundle.consume(fixture.destination, self.root / 'consumed', fixture.current, fixture.files)
            self.assertEqual(receipt, fixture.receipt)
            self.assertEqual((xctestrun.parent / 'Runner.app/Contents/PlugIns/Test.xctest/binary').read_bytes(),
                             b'original native client')
            self.assertEqual(bundle.products_sha256(xctestrun.parent), fixture.receipt['productsSHA256'])
            self.assertEqual(bundle.verify_input(fixture.destination, fixture.current, fixture.files), fixture.receipt)

    def test_client_selectors_require_positive_complete_immutable_identity(self):
        for values in [('', '', ''), ('12', '', ''), ('12', '34', 'a' * 64)]:
            bundle.validate_client_selectors(*values)
        for values in [('0', '', ''), ('-1', '', ''), ('12', '0', 'a' * 64), ('', '34', 'a' * 64),
                       ('12', '34', ''), ('12', '', 'a' * 64), ('12', '34', 'z' * 64), ('12', '34', 'a' * 63)]:
            with self.subTest(values=values), self.assertRaises(ValueError):
                bundle.validate_client_selectors(*values)
        bundle.validate_client_selectors('12', '34', '', require_pair=False)

    def test_client_run_only_selector_rejects_different_source_before_mac_allocation(self):
        with patch.object(bundle, 'api', return_value=self.run) as api:
            bundle.validate_client_source('12', '', '', self.sha)
            with self.assertRaises(ValueError):
                bundle.validate_client_source('12', '', '', 'd' * 40)
            self.assertEqual(api.call_count, 2)
        with patch.object(bundle, 'api') as api:
            bundle.validate_client_source('12', '34', 'a' * 64, 'd' * 40)
            bundle.validate_client_source('', '', '', self.sha)
            api.assert_not_called()
        with patch.object(bundle, 'api', return_value={**self.run, 'repository': {'full_name': 'other/repository'}}), \
                self.assertRaises(ValueError):
            bundle.validate_client_source('12', '', '', self.sha)

    def test_compiled_client_reuse_rejects_missing_or_wrong_pins_before_download(self):
        fixture = self.compiled_client_fixture()
        for artifact_id, digest in [(None, ''), (34, ''), (34, 'e' * 64)]:
            with self.subTest(artifact_id=artifact_id, digest=digest), self.assertRaises(ValueError):
                self.resolve_compiled_fixture(fixture, artifact_id=artifact_id, digest=digest)
            self.assertFalse(fixture.destination.exists())
            self.assertFalse((self.root / 'external-tests-transfer.zip').exists())

    def test_compiled_client_reuse_rejects_any_changed_test_or_shared_input(self):
        fixture = self.compiled_client_fixture()
        for name in fixture.files:
            changed = fixture.files | {name: 'f' * 64}
            with self.subTest(name=name), patch.object(journey, 'output', side_effect=fixture.git_output):
                with self.assertRaisesRegex(ValueError, 'inputs changed'):
                    bundle._compiled_compatibility(self.sha, fixture.files, fixture.current, changed,
                                                   fixture.original, fixture.comparison)
                original = fixture.original | {name: b'other bytes'}
                with self.assertRaisesRegex(ValueError, 'actual Git objects'):
                    bundle._compiled_compatibility(self.sha, fixture.files, fixture.current, fixture.files,
                                                   original, fixture.comparison)

    def test_compiled_client_reuse_rejects_changed_xcode_action_and_build_job(self):
        fixture = self.compiled_client_fixture()
        for name, before, after, reason in (
                (fixture.action, b'runs:', b'runs: # changed', 'Xcode setup action'),
                (fixture.workflow, b'runs-on: macrunner', b'runs-on: other-runner', 'build workflow')):
            unchanged = fixture.original[name]
            fixture.original[name] = unchanged.replace(before, after)
            self.assertNotEqual(fixture.original[name], unchanged)
            with self.subTest(name=name): self.assert_compiled_guard_rejects(fixture, reason)
            fixture.original[name] = unchanged

    def test_compiled_client_workflow_keeps_global_defaults_and_actual_build_job(self):
        workflow = (journey.REPOSITORY / '.github/workflows/external-gui-acceptance.yml').read_text()
        before = re.sub(r'(?m)^      test_bundle_artifact_(?:id|sha256):\n(?:        [^\n]+\n)+', '', workflow)
        self.assertEqual(bundle._workflow_build_view(before), bundle._workflow_build_view(workflow))
        for old, new in [('runs-on: macrunner', 'runs-on: other-runner'),
                         ('python3 scripts/external-gui/test_bundle.py build', 'python3 changed_builder.py build'),
                         ('contents: read', 'contents: write')]:
            changed = workflow.replace(old, new)
            self.assertNotEqual(changed, workflow)
            self.assertNotEqual(bundle._workflow_build_view(changed), bundle._workflow_build_view(workflow))
        changed = workflow.replace("      test_bundle_artifact_id:\n        description:",
                                   "      test_bundle_artifact_id:\n        default: '34'\n        description:", 1)
        self.assertNotEqual(changed, workflow)
        with self.assertRaises(ValueError): bundle._workflow_build_view(changed)

    def test_compiled_client_reuse_rejects_a_producer_outside_the_current_ancestry(self):
        fixture = self.compiled_client_fixture()
        original = copy.deepcopy(fixture.comparison)
        for key, value in [('status', 'diverged'), ('base_commit', {'sha': 'f' * 40}), ('merge_base_commit', {'sha': 'f' * 40})]:
            fixture.comparison[key] = value
            with self.subTest(key=key): self.assert_compiled_guard_rejects(fixture, 'ancestor')
            fixture.comparison = copy.deepcopy(original)
        for key in ('head', 'merge_base'):
            value = fixture.history[key]; fixture.history[key] = 'f' * 40
            with self.subTest(git=key): self.assert_compiled_guard_rejects(fixture, 'ancestry')
            fixture.history[key] = value

    def test_compiled_client_reuse_rejects_incomplete_or_renamed_source_graph(self):
        fixture = self.compiled_client_fixture()
        original = copy.deepcopy(fixture.comparison)
        other = {'sha': 'f' * 40}
        for key, value in [('total_commits', 3), ('commits', []), ('commits', [other, other]),
                           ('commits', [other, {'sha': fixture.current}]),
                           ('commits', original['commits'][::-1]), ('files', []), ('files', original['files'][:2]),
                           ('files', [{**item, 'status': 'added'} for item in original['files']]),
                           ('files', [{**item, 'previous_filename': 'renamed'} for item in original['files']])]:
            fixture.comparison[key] = value
            with self.subTest(key=key, value=value): self.assert_compiled_guard_rejects(fixture, 'ancestor|graph|comparison')
            fixture.comparison = copy.deepcopy(original)
        for key in ('total_commits', 'commits', 'files'):
            fixture.comparison.pop(key)
            with self.subTest(missing=key): self.assert_compiled_guard_rejects(fixture, 'ancestor|comparison')
            fixture.comparison = copy.deepcopy(original)
        fixture.history['files'][0] = ('R100', fixture.history['files'][0][1])
        self.assert_compiled_guard_rejects(fixture, 'status inventory')

    def test_compiled_client_posthoc_rejects_altered_proof_and_consumer_wrong_xcode(self):
        fixture = self.compiled_client_fixture()
        self.resolve_compiled_fixture(fixture)
        path = fixture.destination / 'tests-producer.json'
        producer = journey.read_json(path)
        for mutation in ['missing', 'consumer', 'recipe', 'original']:
            changed = copy.deepcopy(producer)
            if mutation == 'missing': changed.pop('compiledCompatibility')
            elif mutation == 'consumer': changed['compiledCompatibility']['consumerSourceSHA'] = 'f' * 40
            elif mutation == 'recipe': changed['compiledCompatibility']['buildWorkflowSHA256'] = 'f' * 64
            else: changed['compiledCompatibility']['originalSources']['scripts/external-gui/project.yml'] += '\nchanged'
            journey.write_json(path, changed)
            with self.subTest(mutation=mutation), patch.object(journey, 'output', side_effect=fixture.git_output), \
                    self.assertRaises(ValueError):
                bundle.verify_input(fixture.destination, fixture.current, fixture.files)
        journey.write_json(path, producer)
        def changed_xcode(arguments, **kwargs):
            if arguments == ['xcodebuild', '-version']: return b'Xcode 27.2\nBuild version other'
            return fixture.git_output(arguments, **kwargs)
        with patch.object(journey, 'output', side_effect=changed_xcode), self.assertRaisesRegex(ValueError, 'actual Xcode'):
            bundle.consume(fixture.destination, self.root / 'wrong-xcode', fixture.current, fixture.files)
        self.assertFalse((self.root / 'wrong-xcode').exists())

    def test_client_artifact_selectors_reach_release_consumer_and_pre_mac_source_guard(self):
        release = (journey.REPOSITORY / '.github/workflows/release.yml').read_text()
        external = (journey.REPOSITORY / '.github/workflows/external-gui-acceptance.yml').read_text()
        for name in ['test_bundle_artifact_id', 'test_bundle_artifact_sha256']:
            self.assertIn(name + ': ${{ inputs.' + name + ' }}', release)
            self.assertEqual(external.count('      ' + name + ':\n'), 2)
        for workflow in [release, external]:
            self.assertIn('validate_client_source(', workflow)
        self.assertIn('TEST_CLIENT_SHA256:', release)
        self.assertIn('TEST_BUNDLE_ARTIFACT_SHA256:', external)
        source, rest = external.split('  test-build:\n', 1)
        self.assertIn('validate_client_source(', source)
        self.assertIn('needs: cases', rest)
        self.assertIn('--artifact-sha256 "$TEST_BUNDLE_ARTIFACT_SHA256"', rest)
        runtime = rest.split('  test-runtime:\n', 1)[1].split('  acceptance:\n', 1)[0]
        self.assertIn('fetch-depth: 0', runtime)

    def test_fresh_catalog_rejects_old_ambiguous_or_rebound_pack_entries(self):
        entry = {'id': 'musicvideo', 'displayName': 'Music Video', 'tagline': 'Music video production',
                 'version': PACK['version'], 'minAppVersion': PACK['minAppVersion'], 'projectSchema': PACK['projectSchema'],
                 'engineContract': CONTRACT, 'sha256': 'c' * 64, 'url': journey.CATALOG_URL.removesuffix('catalog.json') + f"musicvideo-{PACK['version']}.ngvpack.zip"}
        def check(entries):
            raw = json.dumps({'schema': 'plugins/v2', 'plugins': entries}).encode()
            return journey.fresh_catalog(raw, hashlib.sha256(raw).hexdigest(), 'c' * 64)
        self.assertEqual(check([entry]), entry)
        older, foreign = {**entry, 'version': '0.0.1'}, {**entry, 'version': '99.0.0', 'minAppVersion': '99.0.0'}
        self.assertEqual(check([older, entry, foreign]), entry)
        # The app skips a newer version of another engine contract, so it must not hide the entry it installs.
        for contract in (CONTRACT + 1, 0):
            self.assertEqual(check([entry, {**entry, 'version': '99.0.0', 'engineContract': contract}]), entry)
        for entries in ([older], [entry, entry], [entry, {**entry, 'version': '99.0.0'}],
                        [{**entry, 'minAppVersion': '1.5.8'}],
                        [{**entry, 'projectSchema': 'musicvideo/2.0.0'}], [{**entry, 'sha256': 'd' * 64}],
                        [{**entry, 'url': 'https://example.invalid/substitute.zip'}]):
            with self.subTest(entries=entries), self.assertRaises(ValueError):
                check(entries)
        with self.assertRaises(ValueError):
            journey.fresh_catalog(b'{"schema":"plugins/v2","plugins":[]}', '0' * 64, 'c' * 64)

    def test_fresh_stage_proof_requires_order_actual_150_percent_and_unassigned_track(self):
        screenshot, accessibility = self.root / 'screen.png', self.root / 'screen.ax'
        screenshot.write_bytes(b'\x89PNG\r\n\x1a\nfixture')
        accessibility.write_text('AXWindow Track Choose Attach track disabled')
        visual = {'screenshot': screenshot.name, 'accessibility': accessibility.name,
                  'screenshotSHA256': journey.sha256(screenshot), 'accessibilitySHA256': journey.sha256(accessibility)}
        stages = [{'stage': name, 'evidence': visual.copy()} for name in journey.FRESH_STAGES]
        stages[0]['installedEntries'] = 0
        stages[2].update(scaleLabel=journey.SCALES['1.5'], selectedValue=journey.SCALES['1.5'])
        for index in (4, 5):
            stages[index].update(packID='musicvideo', version=PACK['version'], schema=PACK['projectSchema'])
        stages[-1].update(chooseEnabled=True, attachEnabled=False, trackUploaded=False)
        original = {'schema': 'nexgenvideo/external-fresh-musicvideo/1', 'stages': stages,
                    'actions': [{'target': 'native action ' + str(index)} for index in range(12)]}
        journey.write_json(self.root / 'profile-before-launch.json', {'installedEntries': 0})
        for name in ('bootstrap-binding.json', 'fresh-binding.json'):
            journey.write_json(self.root / name, {'activePlugin': 'musicvideo', 'activePluginVersion': PACK['version'],
                                                 'activePluginProjectSchema': PACK['projectSchema']})
        journey.write_json(self.root / 'journey.json', original)
        self.assertEqual(journey.validate_fresh_stages(self.root), original)
        mutations = []
        value = copy.deepcopy(original); value['stages'][0], value['stages'][1] = value['stages'][1], value['stages'][0]; mutations.append(value)
        value = copy.deepcopy(original); value['stages'][2]['selectedValue'] = '100%'; mutations.append(value)
        value = copy.deepcopy(original); value['stages'][-1]['attachEnabled'] = True; mutations.append(value)
        value = copy.deepcopy(original); value['stages'][5]['version'] = '0.5.8'; mutations.append(value)
        value = copy.deepcopy(original); value['actions'].append({'target': 'Attach track'}); mutations.append(value)
        value = copy.deepcopy(original); value['stages'][0]['evidence']['accessibilitySHA256'] = 'f' * 64; mutations.append(value)
        for value in mutations:
            with self.subTest(value=value), self.assertRaises(ValueError):
                journey.write_json(self.root / 'journey.json', value)
                journey.validate_fresh_stages(self.root)

    def test_downloaded_normal_pack_requires_exact_installed_files_and_rejects_escapes(self):
        archive = io.BytesIO()
        with zipfile.ZipFile(archive, 'w') as zipped:
            zipped.writestr('musicvideo.ngvpack/Contents/Info.plist', b'exact pinned metadata')
        installed = self.root / 'installed-pack'
        (installed / 'Contents').mkdir(parents=True)
        info = installed / 'Contents/Info.plist'
        info.write_bytes(b'exact pinned metadata')
        self.assertRegex(journey.verify_downloaded_pack(archive.getvalue(), installed), '^[a-f0-9]{64}$')
        info.write_bytes(b'different installed metadata')
        with self.assertRaises(ValueError):
            journey.verify_downloaded_pack(archive.getvalue(), installed)
        bad = io.BytesIO()
        with zipfile.ZipFile(bad, 'w') as zipped:
            zipped.writestr('musicvideo.ngvpack/../outside', b'escape')
        with self.assertRaises(ValueError):
            journey.verify_downloaded_pack(bad.getvalue(), installed)

    def test_fresh_workflow_gates_runner_on_exact_dmg_source_catalog_and_pack(self):
        text = (journey.REPOSITORY / '.github/workflows/external-gui-acceptance.yml').read_text()
        step = text.split('      - name: Select independent user journeys\n', 1)[1].split('      - name:', 1)[0]
        code = step.split("          python3 - <<'PY'\n", 1)[1].split('          PY', 1)[0]
        code = '\n'.join(line[10:] for line in code.splitlines())
        values = {'SCENARIO': 'normal-fresh-musicvideo', 'INTERFACE_SCALE': '1.5', 'ARTIFACT_MODE': 'dmg',
                  'EXPECTED_DMG_SHA256': '1' * 64, 'TEST_BUNDLE_RUN_ID': '', 'TEST_BUNDLE_ARTIFACT_ID': '',
                  'TEST_BUNDLE_ARTIFACT_SHA256': '', 'RETAINED_SOURCE': self.sha, 'RETAINED_RUN': '12',
                  'RETAINED_ARTIFACT': '34', 'RETAINED_DIGEST': '2' * 64, 'VERIFIED_PR_RUN': '56',
                  'FIXTURE_ARTIFACT': '', 'FIXTURE_SHA': '', 'EXPECTED_CATALOG_SHA256': '3' * 64,
                  'EXPECTED_PACK_SHA256': '4' * 64, 'GITHUB_SHA': self.sha, 'GITHUB_OUTPUT': str(self.root / 'fresh-output')}
        variants = [({}, True), ({'INTERFACE_SCALE': 'all'}, False), ({'ARTIFACT_MODE': 'app'}, False),
                    ({'VERIFIED_PR_RUN': ''}, False), ({'EXPECTED_CATALOG_SHA256': ''}, False),
                    ({'EXPECTED_PACK_SHA256': ''}, False), ({'FIXTURE_ARTIFACT': '78'}, False),
                    ({'SCENARIO': 'journey'}, False)]
        variants += [({'SCENARIO': 'normal-fresh-local-musicvideo'}, True),
                     ({'SCENARIO': 'normal-fresh-local-musicvideo', 'RETAINED_SOURCE': 'f' * 40}, False),
                     ({'SCENARIO': 'normal-fresh-local-musicvideo', 'ARTIFACT_MODE': 'app'}, False)]
        for changes, accepted in variants:
            with self.subTest(changes=changes):
                result = subprocess.run([sys.executable, '-c', code], stdin=subprocess.DEVNULL, capture_output=True,
                                        env=os.environ | values | changes, timeout=20)
                self.assertEqual(result.returncode == 0, accepted, result.stderr.decode())
        lineage = self.root / 'lineage'
        lineage.mkdir()
        def git(*arguments):
            return subprocess.run(['git', *arguments], cwd=lineage, stdin=subprocess.DEVNULL, capture_output=True,
                                  text=True, check=True, timeout=30).stdout.strip()
        def commit(name):
            (lineage / name).parent.mkdir(parents=True, exist_ok=True)
            (lineage / name).write_text(name)
            git('add', '.')
            git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.test', 'commit', '--quiet', '-m', name)
            return git('rev-parse', 'HEAD')
        git('init', '--quiet')
        product = commit('Package.swift')
        harness = commit('scripts/external-gui/NexGenVideoExternalUITests/UserJourneyTests.swift')
        workflow = commit('.github/workflows/external-gui-acceptance.yml')
        changed_product = commit('Sources/NexGenVideo/App/AppDelegate.swift')
        local = {'SCENARIO': 'normal-fresh-local-musicvideo',
                 'PYTHONPATH': os.pathsep.join(str(journey.REPOSITORY / name) for name in ('scripts', 'scripts/external-gui'))}
        for source, head, accepted in ((product, harness, True), (product, workflow, True), (harness, workflow, True),
                                       (product, changed_product, False), (harness, product, False),
                                       ('f' * 40, harness, False)):
            with self.subTest(source=source, head=head):
                result = subprocess.run([sys.executable, '-c', code], cwd=lineage, stdin=subprocess.DEVNULL,
                                        capture_output=True, timeout=20,
                                        env=os.environ | values | local | {'RETAINED_SOURCE': source, 'GITHUB_SHA': head})
                self.assertEqual(result.returncode == 0, accepted, result.stderr.decode())
                if not accepted:
                    self.assertIn('qualified original Musicvideo pack lineage', result.stderr.decode())

    def test_internal_local_pack_requires_both_the_mounted_receipt_and_the_selected_archive(self):
        source, dmg, pack = 'a' * 40, '1' * 64, '2' * 64
        mounted = dict(sourceSHA=source, dmgSHA256=dmg, packArchive='musicvideo.ngvpack.zip', packOrigin='mounted-dmg',
                       packArchiveSHA256=pack, mountedPackTreeSHA256='3' * 64, packTreeSHA256='3' * 64,
                       mountedAppTreeSHA256='4' * 64)
        before = dict(candidateKind='signed-journey', buildSourceSHA=source, harnessSourceSHA=source, changedPaths=[])
        with patch.dict(os.environ, RUNNER_TEMP=str(self.root), GITHUB_SHA=source):
            for item, selected, valid in ((mounted, pack, True), (mounted, '9' * 64, False),
                                         (dict(mounted, packTreeSHA256='9' * 64), pack, False),
                                         (None, pack, False)):
                with self.subTest(item=item, selected=selected), patch.object(journey, 'read_json',
                        return_value=dict(before, mountedInternalImage=item)):
                    if valid:
                        self.assertEqual(journey.qualified_local_pack(source, dmg, selected), item)
                    else:
                        with self.assertRaises(ValueError):
                            journey.qualified_local_pack(source, dmg, selected)
        harness = 'c' * 40
        tooling = ['scripts/external-gui/NexGenVideoExternalUITests/UserJourneyTests.swift', 'scripts/release_checkpoint.py']
        with patch.dict(os.environ, RUNNER_TEMP=str(self.root), GITHUB_SHA=harness):
            for receipt, item, selected, valid in (
                    (dict(before, harnessSourceSHA=harness, changedPaths=tooling), mounted, pack, True),
                    (dict(before, harnessSourceSHA=harness, changedPaths=tooling + ['Sources/NexGenVideo/App/AppDelegate.swift']),
                     mounted, pack, False),
                    (dict(before, harnessSourceSHA=harness, changedPaths=['Package.resolved']), mounted, pack, False),
                    (dict(before, harnessSourceSHA=harness, changedPaths=None), mounted, pack, False),
                    (dict(before, harnessSourceSHA=harness, changedPaths=tooling), dict(mounted, sourceSHA=harness), pack, False),
                    (dict(before, harnessSourceSHA=source, changedPaths=tooling), mounted, pack, False)):
                with self.subTest(receipt=receipt, item=item), patch.object(journey, 'read_json',
                        return_value=dict(receipt, mountedInternalImage=item)):
                    if valid:
                        self.assertEqual(journey.qualified_local_pack(source, dmg, selected), item)
                    else:
                        with self.assertRaises(ValueError):
                            journey.qualified_local_pack(source, dmg, selected)

    def test_local_dmg_case_keeps_the_old_catalog_case_distinct_and_binds_the_mounted_pack(self):
        def catalog(*rows):
            return json.dumps({'schema': 'plugins/v2', 'plugins': [
                {'id': 'musicvideo', 'version': version, 'minAppVersion': minimum, 'engineContract': CONTRACT} for version, minimum in rows]}).encode()
        minimum = PACK['minAppVersion']
        raw = catalog(('0.0.1', minimum), ('99.0.0', '99.0.0'))
        newer = catalog(('0.0.1', minimum), (PACK['version'], minimum))
        empty = json.dumps({'schema': 'plugins/v2', 'plugins': []}).encode()
        digest, pack = hashlib.sha256(raw).hexdigest(), '2' * 64
        mounted = {'packArchiveSHA256': pack}
        self.assertEqual(journey.local_catalog(raw, digest, pack, mounted=mounted)['plugins'][0]['version'], '0.0.1')
        with self.assertRaises(ValueError): journey.fresh_catalog(raw, digest, pack)
        for value, expected, selected in [(raw, '0' * 64, pack), (raw, digest, 'f' * 64),
                (newer, hashlib.sha256(newer).hexdigest(), pack), (empty, hashlib.sha256(empty).hexdigest(), pack)]:
            with self.subTest(value=value), self.assertRaises(ValueError):
                journey.local_catalog(value, expected, selected, mounted=mounted)

    def test_local_pack_proofs_bind_the_mounted_image_run_and_native_log(self):
        mounted = {'packArchiveSHA256': '2' * 64, 'mountedPackTreeSHA256': '3' * 64}
        environment = {'GITHUB_ACTIONS': 'true', 'GITHUB_REPOSITORY': 'iret77/nexgenvideo', 'GITHUB_JOB': 'acceptance',
                       'GITHUB_RUN_ATTEMPT': '1', 'GITHUB_RUN_ID': '555', 'GITHUB_SHA': 'c' * 40}
        for case in ('valid', 'dmgSHA256', 'packTreeSHA256', 'runID', 'sourceSHA', 'log', 'durable', 'current-run', 'current-attempt'):
            for name in ('pack-source-signature.log', 'pack-signature.log'):
                context = 'local-dmg' if name.startswith('pack-source') else 'local-installed'
                for each, file in (('local-dmg', 'pack-source-signature.log'), ('local-installed', 'pack-signature.log')):
                    log = self.root / (each + '-native.log'); log.write_text('native ' + each)
                    journey.write_json(self.root / file, {'schema': 'verified-internal-pack/v1', 'context': each,
                        'sourceSHA': 'e' * 40, 'dmgSHA256': 'd' * 64, 'packArchiveSHA256': '2' * 64,
                        'packTreeSHA256': '3' * 64, 'runID': '555', 'nativeLogSHA256': journey.sha256(log)})
                if case in ('dmgSHA256', 'packTreeSHA256', 'runID', 'sourceSHA'):
                    journey.write_json(self.root / name, journey.read_json(self.root / name) | {case: '0'})
                elif case == 'log':
                    (self.root / (context + '-native.log')).write_text('replaced')
                identity = {'runID': '555', 'runAttempt': '1', 'app': {'treeSHA256': 'a' * 64}, 'externalPack': {
                    'guideSHA256': 'b' * 64, 'verificationReuseSHA256': '0' * 64 if case == 'durable'
                    else journey.sha256(self.root / 'pack-source-signature.log')}}
                changed = ({'GITHUB_RUN_ID': '556'} if case == 'current-run'
                           else {'GITHUB_RUN_ATTEMPT': '2'} if case == 'current-attempt' else {})
                with self.subTest(case=case, name=name), patch.dict(os.environ, environment | changed), \
                        patch.object(journey, 'command'), patch.object(journey, 'check_local_pack') as check:
                    validate = lambda: journey.validate_local_pack_reuse(self.root, identity, 'c' * 40, 'e' * 40, 'd' * 64,
                                                                         mounted=mounted)
                    if case == 'valid':
                        validate()
                        self.assertEqual([call.args[1] for call in check.call_args_list],
                                         ['local-dmg-validation', 'local-installed-validation'])
                    else:
                        with self.assertRaises(ValueError): validate()

    def test_local_dmg_stage_proof_requires_real_file_installer_and_exact_saved_pin(self):
        screenshot, accessibility = self.root / 'screen.png', self.root / 'screen.ax'
        screenshot.write_bytes(b'\x89PNG\r\n\x1a\nfixture'); accessibility.write_text('native Install Format Pack and Track')
        visual = {'screenshot': screenshot.name, 'accessibility': accessibility.name,
            'screenshotSHA256': journey.sha256(screenshot), 'accessibilitySHA256': journey.sha256(accessibility)}
        stages = [{'stage': name, 'evidence': visual.copy()} for name in journey.LOCAL_STAGES]
        stages[0]['installedEntries'] = 0
        stages[2].update(scaleLabel=journey.SCALES['1.5'], selectedValue=journey.SCALES['1.5'])
        stages[3].update(packOrigin='mounted-dmg', packFilename='musicvideo.ngvpack')
        for index in (4, 5): stages[index].update(packID='musicvideo', version=PACK['version'], schema=PACK['projectSchema'])
        identifier = '17EA4564-5386-4C2E-8C6F-040CEA7F0ECE'
        generation = self.root / 'track-working-generation.txt'
        generation.write_text('0DF51A37-E4B4-47C8-950C-62616FB7F261')
        window = self.root / 'track-window-accessibility.txt'
        window.write_text('Track Choose… Attach track')
        journey.write_json(self.root / 'track-working-ngv.json', {'id': identifier})
        journey.write_json(self.root / 'track-working-media.json', {'intakeRoleByAssetID': {}})
        originals = {n: journey.sha256(self.root / ('track-working-' + n)) for n in ('media.json', 'ngv.json')}
        stages[-1].update(chooseEnabled=True, attachEnabled=False, trackUploaded=False, lyricsCardVisible=False,
            workingKey='p-' + identifier, generationSHA256=journey.sha256(generation), windowAXSHA256=journey.sha256(window),
            rootEntries=['.ngv-open-generation', 'media.json', 'ngv.json', 'pipeline'],
            pipelineEntries=['audio'], audioEntries=[], workingFiles=originals)
        original = {'schema': 'nexgenvideo/external-local-musicvideo/1', 'stages': stages,
            'actions': [{'target': 'normal native action ' + str(index)} for index in range(12)]}
        journey.write_json(self.root / 'profile-before-launch.json', {'installedEntries': 0})
        journey.write_json(self.root / 'fresh-binding.json', {'id': identifier, 'activePlugin': 'musicvideo', 'activePluginVersion': PACK['version'],
            'activePluginProjectSchema': PACK['projectSchema']})
        journey.write_json(self.root / 'journey.json', original)
        self.assertEqual(journey.validate_local_stages(self.root), original)
        variants = []
        for index, key, value in [(0, 'installedEntries', 1), (3, 'packOrigin', 'preseeded-library'),
                (3, 'packFilename', 'other.ngvpack'), (5, 'version', '0.5.8'), (6, 'attachEnabled', True),
                (6, 'audioEntries', ['assigned.wav']), (6, 'workingKey', 'p-other'), (6, 'lyricsCardVisible', True)]:
            changed = copy.deepcopy(original); changed['stages'][index][key] = value; variants.append(changed)
        changed = copy.deepcopy(original); changed['schema'] = 'nexgenvideo/external-fresh-musicvideo/1'; variants.append(changed)
        for value in variants:
            journey.write_json(self.root / 'journey.json', value)
            with self.subTest(value=value), self.assertRaises(ValueError): journey.validate_local_stages(self.root)



if __name__ == '__main__':
    unittest.main()
