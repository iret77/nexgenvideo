from pathlib import Path
import subprocess
import tempfile
import unittest

import product_fingerprint as fingerprint

DRIVER = 'Sources/NexGenVideo/App/PlanningFlowAcceptance.swift'
SWITCHED_DRIVER = 'Sources/NexGenVideo/App/WorkspaceUIAcceptance.swift'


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


class DriverReachTests(unittest.TestCase):
    def reach(self, driver):
        with tempfile.TemporaryDirectory() as directory:
            for name, text in {SWITCHED_DRIVER: driver, DRIVER: 'enum PlanningFlowAcceptance { static func locate() {} }\n',
                               'Sources/NexGenVideo/Editor/View.swift': 'func body() { if WorkspaceUIAcceptance.isRequested {} }\n'}.items():
                path = Path(directory) / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)
            return set(fingerprint.driver_reach(Path(directory))[0])

    def test_a_driver_called_by_a_product_reached_member_is_reached_too(self):
        for body in ('static var isRequested: Bool { PlanningFlowAcceptance.locate(); return true }',
                     'static var isRequested: Bool { switched }\n    static let switched = probe()\n'
                     '    static func probe() -> Bool {\n        PlanningFlowAcceptance.locate()\n        return true\n    }'):
            with self.subTest(body=body):
                self.assertEqual(self.reach('enum WorkspaceUIAcceptance {\n    ' + body + '\n}\n'), {SWITCHED_DRIVER, DRIVER})

    def test_a_driver_called_only_behind_the_switch_is_not_reached(self):
        self.assertEqual(self.reach('enum WorkspaceUIAcceptance {\n    static var isRequested: Bool { false }\n'
                                    '    static func runIfRequested() { let probe = 1; PlanningFlowAcceptance.locate() }\n}\n'),
                         {SWITCHED_DRIVER})


class RepositoryInventoryTests(unittest.TestCase):
    """Guards the inventory against the actual repository: each turns red when product code or bundling grows."""

    def test_product_code_reaches_only_the_listed_drivers(self):
        reached, foreign = fingerprint.driver_reach()
        unexpected = {path: sorted(callers)[:5] for path, callers in reached.items()
                      if path not in fingerprint.PRODUCT_DRIVERS}
        self.assertEqual(unexpected, {}, 'Product code calls these acceptance drivers; list them in PRODUCT_DRIVERS')
        self.assertEqual(foreign, [], 'Acceptance drivers must not extend product types')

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
