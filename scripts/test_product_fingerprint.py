from pathlib import Path
import subprocess
import tempfile
import unittest

import product_fingerprint as fingerprint

DRIVER = 'Sources/NexGenVideo/App/PlanningFlowAcceptance.swift'
SWITCHED_DRIVER = 'Sources/NexGenVideo/App/WorkspaceUIAcceptance.swift'


def plist(build='183', version='0.8.0', extra=''):
    return ('<plist version="1.0">\n<dict>\n\t<key>CFBundleShortVersionString</key>\n\t<string>' + version
            + '</string>\n\t<key>CFBundleVersion</key>\n\t<string>' + build + '</string>\n' + extra + '</dict>\n</plist>\n')


class Repository:
    """A synthetic repository with the product layout; every commit is made explicitly."""

    def __init__(self, root):
        self.root = Path(root)
        self.git('init', '-q', '-b', 'main')
        self.write({'Package.swift': '// package\n', 'Sources/NexGenVideo/App/main.swift': 'print(1)\n',
                    DRIVER: 'enum PlanningFlowAcceptance {}\n', SWITCHED_DRIVER: 'enum WorkspaceUIAcceptance {}\n',
                    'scripts/bundle.sh': '#!/bin/bash\n', 'scripts/workspace_ui_acceptance.py': 'CASES = ()\n',
                    'plugins/musicvideo.json': '{}\n', 'docs/notes.md': 'notes\n'})

    def git(self, *arguments):
        return subprocess.run(['git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
                               '-c', 'commit.gpgsign=false', *arguments], cwd=self.root, check=True,
                              capture_output=True, text=True).stdout.strip()

    def write(self, files, message='change'):
        for name, content in files.items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content)
        self.git('add', '-A')
        self.git('commit', '-q', '-m', message)
        return self.git('rev-parse', 'HEAD')

    def head(self):
        return self.git('rev-parse', 'HEAD')


class ProductFingerprintTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.repository = Repository(self.directory.name)
        self.base = self.repository.head()

    def tearDown(self):
        self.directory.cleanup()

    def print_of(self, commit):
        return fingerprint.fingerprint(commit, self.repository.root)

    def unnumbered(self, commit):
        return fingerprint.fingerprint(commit, self.repository.root, build_number=False)

    def test_product_changes_change_the_fingerprint(self):
        for name in ('Sources/NexGenVideo/App/main.swift', 'Package.swift', 'plugins/musicvideo.json',
                     'scripts/bundle.sh', SWITCHED_DRIVER, 'Engine/Package.swift', 'Runtime/bpy/runtime-lock.json'):
            with self.subTest(name=name):
                changed = self.repository.write({name: 'changed ' + name + '\n'})
                self.assertNotEqual(self.print_of(self.base), self.print_of(changed))
                self.repository.git('reset', '-q', '--hard', self.base)

    def test_acceptance_only_changes_keep_the_fingerprint(self):
        changed = self.repository.write({DRIVER: 'enum PlanningFlowAcceptance { static let fixed = 1 }\n',
                                         'Sources/NexGenVideo/App/NewSectionAcceptance.swift': 'enum NewSectionAcceptance {}\n',
                                         'scripts/workspace_ui_acceptance.py': 'CASES = ("planning",)\n',
                                         'docs/notes.md': 'more notes\n'})
        self.assertEqual(self.print_of(self.base), self.print_of(changed))

    def test_a_mode_change_of_a_bundling_script_changes_the_fingerprint(self):
        (self.repository.root / 'scripts/bundle.sh').chmod(0o755)
        self.repository.git('add', '-A')
        self.repository.git('commit', '-q', '-m', 'mode')
        self.assertNotEqual(self.print_of(self.base), self.print_of(self.repository.head()))

    def test_the_fingerprint_reads_the_commit_and_not_the_checkout(self):
        before = self.print_of(self.base)
        (self.repository.root / 'Sources/NexGenVideo/App/main.swift').write_text('print(2)\n')
        self.assertEqual(before, self.print_of(self.base))

    def test_only_the_build_number_can_be_left_out(self):
        path = fingerprint.BUILD_PLIST
        numbered = self.repository.write({path: plist()})

        def same(commit):
            return self.unnumbered(numbered) == self.unnumbered(commit)

        bumped = self.repository.write({path: plist('184')})
        self.assertTrue(same(bumped))
        self.assertNotEqual(self.print_of(numbered), self.print_of(bumped))
        for name, files in {
                'marketing version': {path: plist('184', version='0.8.1')},
                'another key': {path: plist('184', extra='\t<key>LSUIElement</key>\n\t<true/>\n')},
                'a second number': {path: plist('184', extra='\t<key>CFBundleVersion</key>\n\t<string>185</string>\n')},
                'not a number': {path: plist('184-debug')},
                'an empty number': {path: plist('')},
                'another file': {path: plist('184'), 'plugins/musicvideo.json': '{"version": 2}\n'}}.items():
            with self.subTest(name=name):
                self.assertFalse(same(self.repository.write(files)))
                self.repository.git('reset', '-q', '--hard', bumped)
        (self.repository.root / path).chmod(0o755)
        self.repository.git('commit', '-qam', 'mode')
        self.assertFalse(same(self.repository.head()))

    def test_an_abbreviated_commit_is_refused(self):
        with self.assertRaises(ValueError):
            self.print_of(self.base[:12])

    def test_record_binds_the_commit(self):
        value = fingerprint.record(self.base, self.repository.root)
        self.assertEqual((value['schema'], value['commit'], value['fingerprint']),
                         (fingerprint.SCHEMA, self.base, self.print_of(self.base)))


class StringAndCommentTests(unittest.TestCase):
    def test_interpolations_stay_and_text_goes(self):
        code = fingerprint.swift_code('let a = "x // \\(Driver.value) /*"; // Driver.comment\n/* Driver.block */ b()')
        self.assertIn('Driver.value', code)
        self.assertNotIn('comment', code)
        self.assertNotIn('block', code)
        self.assertIn('b()', code)


class RepositoryInventoryTests(unittest.TestCase):
    """Guards the inventory against the actual repository: each turns red when product code or bundling grows."""

    def test_product_code_reaches_only_the_listed_drivers(self):
        reached, foreign = fingerprint.driver_reach()
        unexpected = {path: sorted(callers)[:5] for path, callers in reached.items()
                      if path not in fingerprint.PRODUCT_DRIVERS}
        self.assertEqual(unexpected, {}, 'Product code calls these acceptance drivers; list them in PRODUCT_DRIVERS')
        self.assertEqual(foreign, [], 'Acceptance drivers must not extend product types')

    def test_the_app_plist_has_one_number_the_gate_can_leave_out(self):
        content = (fingerprint.ROOT / fingerprint.BUILD_PLIST).read_bytes()
        self.assertEqual(content.count(b'CFBundleVersion'), 1)
        self.assertEqual(len(fingerprint.BUILD_NUMBER.findall(content)), 1)

    def test_listed_files_exist(self):
        root = fingerprint.ROOT
        for path in sorted(fingerprint.PRODUCT_DRIVERS | fingerprint.SWITCHED_CALLERS):
            with self.subTest(path=path):
                self.assertTrue((root / path).is_file())
                self.assertEqual(fingerprint.is_driver(path), path in fingerprint.PRODUCT_DRIVERS)

    def test_bundling_scripts_are_closed(self):
        self.assertEqual(sorted(fingerprint.bundling_closure() - set(fingerprint.BUNDLING_FILES)), [])

    def test_the_driver_pattern_is_narrow(self):
        self.assertTrue(fingerprint.is_driver('Sources/NexGenVideo/App/ProductionV2OwnerAcceptance.swift'))
        self.assertFalse(fingerprint.is_driver('Sources/NexGenVideo/App/Nested/ProductionV2OwnerAcceptance.swift'))
        self.assertFalse(fingerprint.is_driver('Sources/NexGenVideo/Editor/WorkspaceAcceptanceView.swift'))
        self.assertFalse(fingerprint.is_product('Sources/NexGenVideo/App/ProductionV2OwnerAcceptance.swift'))
        self.assertTrue(fingerprint.is_product('Sources/NexGenVideo/App/main.swift'))
        self.assertFalse(fingerprint.is_product('scripts/workspace_ui_acceptance.py'))


if __name__ == '__main__':
    unittest.main()
