import contextlib
import json
import os
from pathlib import Path
import signal
import tempfile
import unittest
from unittest.mock import patch

import export_recovery_acceptance as export

APP = '''#!/usr/bin/env python3
import json, os, signal
from pathlib import Path
output = Path(os.environ["NGV_WORKSPACE_UI_EVIDENCE"])
stage = os.environ["NGV_EXPORT_RECOVERY_STAGE"]
assert os.environ["DIALOG_SCENARIO"] == "exportrecovery." + stage
if stage == "prepare":
    directory = output / "export-recovery-150"
    directory.mkdir()
    (directory / "restart-state.json").write_text(json.dumps({"processID": os.getpid()}))
    (directory / "process-stop-ready").touch()
    if (output / "exits").exists():
        raise SystemExit(3)
    os.kill(os.getpid(), signal.SIGSTOP)
'''


class Client:
    def __init__(self, report):
        self.report = report
        self.pids = []

    def attach(self, pid):
        self.pids.append(pid)

    def check(self):
        pass


class ExportRecoveryTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.output = self.root / 'evidence'
        self.output.mkdir()
        self.app = self.root / 'NexGenVideo.app/Contents/MacOS/NexGenVideo'
        self.app.parent.mkdir(parents=True)
        self.app.write_text(APP)
        self.app.chmod(0o755)
        self.sessions = []

    def run_stages(self, products=True):
        @contextlib.contextmanager
        def session(app, environment, evidence, scenario, *, scale):
            self.assertEqual((app, evidence, scale), (self.app.parents[2], self.output.resolve(), 150))
            report = self.root / scenario
            report.mkdir()
            row = {'scenario': scenario, 'client': Client(report), 'finished': False}
            self.sessions.append(row)
            environment['DIALOG_SCENARIO'] = scenario
            yield row['client'] if products else None
            row['finished'] = True
        with patch.object(export, 'session', session):
            text, code = export.run_export_recovery(self.app, self.output, 1.5)
        return [json.loads(line) for line in text.splitlines() if line.startswith('{')], code

    def test_each_stage_has_its_own_dialog_test_bound_to_its_process(self):
        events, code = self.run_stages()
        self.assertEqual(code, 0, events)
        self.assertEqual([row['scenario'] for row in self.sessions], ['exportrecovery.prepare', 'exportrecovery.resume'])
        self.assertTrue(all(row['finished'] for row in self.sessions))
        self.assertEqual([row['client'].pids for row in self.sessions], [[event['processID']] for event in events])
        self.assertEqual([(event['exitCode'], event['observedSIGSTOP']) for event in events], [(-signal.SIGKILL, True), (0, False)])

    def test_a_stage_that_exits_instead_of_stopping_fails_without_waiting_for_its_panels(self):
        (self.output / 'exits').touch()
        events, code = self.run_stages()
        self.assertEqual((code, len(events)), (3, 1))
        self.assertFalse(events[0]['observedSIGSTOP'])
        self.assertFalse(self.sessions[0]['finished'])

    def test_a_run_without_dialog_products_starts_no_app(self):
        with self.assertRaisesRegex(ValueError, 'file dialog XCTest'):
            self.run_stages(products=False)
        self.assertFalse((self.output / 'export-recovery-150').exists())


if __name__ == '__main__':
    unittest.main()
