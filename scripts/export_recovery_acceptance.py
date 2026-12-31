"""Stop and terminate only this driver's encoder process, then reopen its genuine recovery state."""
import json
import os
from pathlib import Path
import signal
import subprocess
import time

from file_dialog_ui import session, wait_for_native

STAGES = ('prepare', 'resume')
PREPARE_LIMIT_SECONDS, STAGE_LIMIT_SECONDS = 240, 180


class StageFailed(Exception):
    """Leaves the dialog session without waiting for panels a failed stage never opened."""


def wait_for_stop(process, client, directory):
    """The exit code after ending the stopped encoder, and whether it had stopped itself."""
    client.attach(process.pid)
    deadline = time.monotonic() + PREPARE_LIMIT_SECONDS
    ready = directory / 'process-stop-ready'
    while time.monotonic() < deadline:
        client.check()
        if process.poll() is not None:
            return process.returncode or 1, False
        if ready.exists():
            pid, status = os.waitpid(process.pid, os.WUNTRACED | os.WNOHANG)
            if pid == process.pid and os.WIFSTOPPED(status) and os.WSTOPSIG(status) == signal.SIGSTOP:
                state = json.loads((directory / 'restart-state.json').read_text())
                if state['processID'] != process.pid: raise ValueError('The stopped process does not own the real export job')
                process.kill(); return process.wait(timeout=10), True
            if pid == process.pid and (os.WIFEXITED(status) or os.WIFSIGNALED(status)):
                process.returncode = os.waitstatus_to_exitcode(status); return process.returncode or 1, False
        time.sleep(.05)
    return 124, False


def run_export_recovery(executable, output, scale):
    output = Path(output).resolve(); percent = round(scale * 100); directory = output / f'export-recovery-{percent}'
    chunks = []
    for stage in STAGES:
        environment = {**os.environ, 'NGV_WORKSPACE_UI_ACCEPTANCE': '1', 'NGV_WORKSPACE_UI_EVIDENCE': str(output),
            'NGV_WORKSPACE_UI_SCALE': str(scale), 'NGV_WORKSPACE_UI_CASE': 'exportrecovery',
            'NGV_EXPORT_RECOVERY_STAGE': stage, 'NGV_INSPECTOR_UI_ACCEPTANCE': '1'}
        logfile = output / f'export-recovery-{percent}-{stage}.log'
        event = {'event': 'export-recovery-process', 'stage': stage, 'scale': scale}
        stopped, code = False, 124
        try:
            # Each stage is its own process, so each has its own dialog test.
            with session(Path(executable).parents[2], environment, output, 'exportrecovery.' + stage, scale=percent) as client, \
                    logfile.open('w') as log:
                if client is None:
                    raise ValueError('The exportrecovery case requires the file dialog XCTest from the app producer')
                process = subprocess.Popen([str(executable), '-ApplePersistenceIgnoreState', 'YES', '-AppleLanguages', '(en)', '-AppleLocale', 'en_US'],
                    stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, env=environment, text=True)
                event['processID'] = process.pid
                try:
                    if stage == 'prepare': code, stopped = wait_for_stop(process, client, directory)
                    else: code = wait_for_native(process, client, STAGE_LIMIT_SECONDS)
                except (subprocess.TimeoutExpired, OSError, ValueError, KeyError, RuntimeError) as error:
                    event['error'] = str(error)
                finally:
                    if process.poll() is None:
                        process.kill(); process.wait(timeout=10)
                if (code != -signal.SIGKILL or not stopped) if stage == 'prepare' else code != 0:
                    raise StageFailed()
        except StageFailed:
            pass
        chunks.append(logfile.read_text(errors='replace'))
        chunks.append(json.dumps({**event, 'exitCode': code, 'observedSIGSTOP': stopped}) + '\n')
        if stage == 'prepare' and (not stopped or code != -signal.SIGKILL): return ''.join(chunks), code if code > 0 else 1
        if stage == 'resume' and code: return ''.join(chunks), code
    return ''.join(chunks), 0
