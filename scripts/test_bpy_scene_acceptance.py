import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest.mock import patch

import yaml

import bpy_scene_acceptance as acceptance

WORKFLOW = Path(__file__).resolve().parents[1] / '.github/workflows/bpy-runtime-acceptance.yml'
CONTENTS = 'Contents/XPCServices/NexGenVideoBpyService0.xpc/Contents/'
EXECUTABLES = dict(supervisor=CONTENTS + 'MacOS/NexGenVideoBpySupervisor',
                   worker=CONTENTS + 'Resources/BpyRuntime/python/bin/python3.13')
SERVICE = -1
APP = '''\
#!{python}
import os, signal, subprocess, sys, time
from pathlib import Path
pids = Path({pids!r})
role = sys.argv[1] if sys.argv[1] in ("supervisor", "worker") else "host"
if role == "worker":
    time.sleep(60)
if role == "host" and {mode!r} == "no-worker":
    raise SystemExit(0)
parent = os.getppid()
child = subprocess.Popen([sys.executable, __file__, "supervisor" if role == "host" else "worker"])
(pids / ("supervisor" if role == "host" else "worker")).write_text(str(child.pid))
while role == "host" or os.getppid() == parent:
    time.sleep(.01)
if {mode!r} == "orphan":
    raise SystemExit(0)
child.kill()
child.wait()
'''


class RecordedProcesses:
    def __init__(self, installed, pids, allowed=(), services=1):
        self.installed, self.pids, self.allowed, self.services = installed, pids, allowed, services

    def role(self, pid):
        for role in EXECUTABLES:
            path = self.pids / role
            if path.exists() and path.read_text() == str(pid):
                return role
        return None

    def children(self, pid):
        role = {None: 'supervisor', 'supervisor': 'worker'}.get(self.role(pid))
        path = self.pids / role if role else None
        return [int(path.read_text())] if path and path.exists() and path.read_text() else []

    def identity(self, pid):
        state = subprocess.run(['ps', '-o', 'stat=', '-p', str(pid)], capture_output=True, text=True).stdout.strip()
        role = self.role(pid)
        if not state or state.startswith('Z') or role is None:
            return None
        return dict(pid=pid, executable=str(self.installed / EXECUTABLES[role]))

    def denied(self, pid, operation, path=None):
        role = 'service' if pid == SERVICE else self.role(pid)
        return role is not None and f'{role} {operation}' not in self.allowed and not str(path).startswith(str(self.installed))

    def running(self, executable):
        return [dict(pid=SERVICE, executable=str(executable))] * self.services


class HostCrashTests(unittest.TestCase):
    def check(self, mode='clean', **state):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            installed, pids, evidence = root / 'NexGenVideo.app', root / 'pids', root / 'evidence'
            pids.mkdir()
            evidence.mkdir()
            executable = installed / 'Contents/MacOS/NexGenVideo'
            executable.parent.mkdir(parents=True)
            executable.write_text(APP.format(python=sys.executable, pids=str(pids), mode=mode))
            executable.chmod(0o755)
            processes = RecordedProcesses(installed, pids, **state)
            try:
                result = acceptance.verify_host_crash(installed, root, evidence, processes, 10, .5 if mode == 'orphan' else 10)
                self.assertEqual(json.loads((evidence / 'host-crash/host-crash.json').read_bytes()), result)
                return result
            finally:
                for role in EXECUTABLES:
                    if (pids / role).exists():
                        self.assertIsNone(processes.identity(int((pids / role).read_text())), role + ' is still running')

    def test_a_crashed_app_leaves_no_blender_process(self):
        result = self.check()
        self.assertEqual(set(result['sandboxRefusals'].values()), {True})

    def test_a_surviving_worker_fails_the_check_and_is_stopped(self):
        with self.assertRaisesRegex(ValueError, 'survived the app.*python3.13'):
            self.check('orphan')

    def test_an_app_without_a_worker_cannot_pass(self):
        with self.assertRaisesRegex(ValueError, 'before a Blender worker ran'):
            self.check('no-worker')

    def test_every_open_sandbox_permission_fails_the_check(self):
        for permission in ('worker network-outbound', 'worker process-fork', 'worker signal', 'worker file-read-data',
                           'worker file-write-data', 'worker process-exec*', 'service network-outbound',
                           'service file-read-data', 'service file-write-data'):
            with self.subTest(permission=permission), self.assertRaisesRegex(ValueError, 'not confined: ' + permission):
                self.check(allowed=(permission,))

    def test_an_unidentified_service_cannot_pass(self):
        for services in (0, 2):
            with self.subTest(services=services), self.assertRaisesRegex(ValueError, 'not running exactly once'):
                self.check(services=services)


class SceneAcceptanceTests(unittest.TestCase):
    def run_main(self, scope, source='a' * 40, trees=('tree', 'tree', 'tree')):
        calls = []
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            installed = root / 'Applications/NexGenVideo.app'

            def command(arguments, check):
                calls.append(arguments[0])
                if arguments[0] == 'ditto':
                    (installed / 'Contents').mkdir(parents=True)
                    (installed / 'Contents/Info.plist').write_bytes(plistlib.dumps(dict(NGVSourceCommit='a' * 40)))

            with patch.object(acceptance, 'INSTALLED', installed), patch.object(acceptance, 'Processes'), \
                    patch.object(acceptance, 'tree_sha256', side_effect=trees), \
                    patch.object(acceptance.subprocess, 'run', side_effect=command), \
                    patch.object(acceptance, 'execute_history', side_effect=lambda *_, scope: calls.append(scope)), \
                    patch.object(acceptance, 'verify_host_crash', side_effect=lambda *_: calls.append('crash')), \
                    patch.object(sys, 'argv', ['check', 'app', '--scope', scope, '--source-sha', source,
                                               '--work', str(root / 'work')]):
                try:
                    acceptance.main()
                finally:
                    self.assertEqual((root / 'work/evidence/verified.json').exists(), sys.exc_info()[0] is None)
        return calls

    def test_the_crash_follows_the_ordinary_scene(self):
        self.assertEqual(self.run_main('scene-history'), ['ditto', 'codesign', 'scene-history', 'crash'])
        self.assertEqual(self.run_main('scene-editing'), ['ditto', 'codesign', 'scene-editing'])

    def test_a_different_or_changed_app_is_refused(self):
        for change in (dict(source='b' * 40), dict(trees=('tree', 'other')), dict(trees=('tree', 'tree', 'other'))):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.run_main('scene-history', **change)

    def test_the_workflow_runs_both_scopes_on_the_app_it_verified(self):
        job = yaml.safe_load(WORKFLOW.read_text())['jobs']['runtime']
        self.assertEqual(job['strategy'], {'fail-fast': False, 'matrix': {'scope': ['scene-history', 'scene-editing']}})
        names = [step.get('name') for step in job['steps']]
        verify, scene = names.index('Verify the exact app'), names.index('Exercise the scene workflow on the verified app')
        self.assertLess(verify, scene)
        for step in job['steps']:
            self.assertNotIn('continue-on-error', step)
        self.assertNotIn('if', job['steps'][scene])
        self.assertEqual(textwrap.dedent(job['steps'][scene]['run']).split(),
                         ['python3', 'scripts/bpy_scene_acceptance.py', '"$RUNNER_TEMP/relocated/NexGenVideo.app"', '\\',
                          '--scope', '"$SCOPE"', '--source-sha', '"$EXPECTED_SOURCE"', '--work', '"$RUNNER_TEMP/bpy-scene"'])


if __name__ == '__main__':
    unittest.main()
