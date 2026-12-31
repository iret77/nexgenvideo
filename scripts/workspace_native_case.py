"""Run one native case, preserving partial logs and exact per-case evidence."""
import json
import os
from pathlib import Path
import pwd
import stat
import subprocess
import sys
import time

from file_dialog_ui import session, wait_for_native
from workspace_ui_acceptance import ALL_CASES, case_scales, parse_events
from workspace_native_evidence import validate_case


def atomic_json(path, value):
    temporary = path.with_suffix(path.suffix + '.pending')
    temporary.write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')
    temporary.replace(path)


# Seconds without new case evidence: twice the longest in-app wait budget between evidence writes on the case's path.
IDLE_LIMITS = {'storyboard': 120, 'genericnle': 180, 'filmreview': 240, 'corefilmreview': 240, 'hoststates': 600}


# A signalled app leaves its reason only in crash logs, so they join the case evidence.
def record_crash(output, pid, started):
    summary = {'pid': pid, 'crashReports': []}
    try:
        directories = (Path(pwd.getpwuid(os.getuid()).pw_dir) / 'Library/Logs/DiagnosticReports',
                       Path('/Library/Logs/DiagnosticReports'))
        # ReportCrash writes its report after the process is gone.
        deadline = time.monotonic() + 45
        while True:
            for directory in directories:
                try:
                    candidates = sorted(directory.glob('NexGenVideo*.ips'))
                except OSError:
                    continue
                for path in candidates:
                    try:
                        info = path.lstat()
                        if path.is_symlink() or not path.is_file() or info.st_mtime < started or info.st_size > 32 * 1024 * 1024:
                            continue
                        (output / 'crash-reports').mkdir(exist_ok=True)
                        destination = output / 'crash-reports' / (str(len(summary['crashReports'])) + '-' + path.name)
                        destination.write_bytes(path.read_bytes())
                        summary['crashReports'].append({'original': str(path), 'file': destination.name, 'bytes': info.st_size})
                    except OSError:
                        continue
            if summary['crashReports'] or time.monotonic() >= deadline:
                break
            time.sleep(1)
        for home in (os.environ.get('CFFIXED_USER_HOME'), pwd.getpwuid(os.getuid()).pw_dir):
            if not home or 'crashLog' in summary:
                continue
            crash_log = Path(home) / 'Library/Logs/NexGenVideo/crash.log'
            try:
                info = crash_log.lstat()
                if not crash_log.is_symlink() and crash_log.is_file() and info.st_mtime >= started and info.st_size <= 8 * 1024 * 1024:
                    (output / 'app-crash.log').write_bytes(crash_log.read_bytes())
                    summary['crashLog'] = {'path': str(crash_log), 'bytes': info.st_size}
            except OSError:
                continue
        try:
            shown = subprocess.run(['/usr/bin/log', 'show', '--style', 'compact', '--last', '10m',
                                    '--predicate', 'processID == ' + str(pid)],
                                   stdin=subprocess.DEVNULL, capture_output=True, timeout=60, check=False)
            (output / 'app-unified.log').write_bytes(shown.stdout[-8 * 1024 * 1024:] + shown.stderr[-64 * 1024:])
            summary['unifiedLog'] = {'exit': shown.returncode, 'bytes': len(shown.stdout)}
        except (OSError, subprocess.SubprocessError) as error:
            summary['unifiedLog'] = {'error': type(error).__name__}
        atomic_json(output / 'crash-evidence.json', summary)
    except Exception:
        print('Native crash evidence incomplete', file=sys.stderr)


BATCH_LIMIT_SECONDS = 300


# Only ends a hung section; the longest one takes 372 s on macrunner and up to three times that on a hosted Mac.
SECTION_TIMEOUT_SECONDS = 1800


def timeout_for(case, section=None):
    if section is not None:
        return SECTION_TIMEOUT_SECONDS
    # The idle limit stops a stalled film review; the total only bounds a run that keeps producing evidence.
    if case in {'filmreview', 'corefilmreview'}:
        return 2400
    # Each backend runs a 34-shot review with preparation, cancellation and a 300-second context stall limit.
    if case == 'hoststates':
        return 1800
    # One take (about 530 s) or two (about 730 s on macrunner) with every repair decision, then the whole film; a hosted Mac is slower.
    if case in {'aienhanced', 'framecontinuation', 'nativeextension'}:
        return 1800
    # Native editing and export precede the rendered adjustment and undo comparisons.
    # The export formats pass through 21 file dialogs besides their exports.
    if case in {'genericnle', 'exportformats'}:
        return 1200
    if case in {'modelchoice', 'filmflow', 'analysis', 'ledger', 'captionrevision', 'layeredtimeline',
                'animatedstill', 'frames', 'performance', 'performanceroles', 'storyboard'}:
        return 600
    if case in {'embeddedtools', 'mediabrowser', 'timelineediting', 'chronologynegative', 'sanitynegative', 'manualvideomodes',
                'sourceoperations', 'appnle', 'animationaudio', 'manualgeneration', 'textcaptions'}:
        return 360
    return 180 if case in {'planning', 'medialibrary'} else 90


def evidence_progress(output):
    count, latest, size = 0, 0, 0
    for path in output.rglob('*'):
        try:
            status = path.stat()
        except OSError:
            continue
        count, latest, size = count + 1, max(latest, status.st_mtime_ns), size + status.st_size
    return count, latest, size


# Names what kept changing in the evidence, the input of the idle limit, when a case does not complete.
def latest_writes(output, limit=8):
    rows = []
    for path in output.rglob('*'):
        try:
            status = path.lstat()
        except OSError:
            continue
        name = str(path.relative_to(output)) + ('/' if stat.S_ISDIR(status.st_mode) else '')
        if name != 'case-result.json':
            rows.append((status.st_mtime_ns, name))
    end = time.time_ns()
    return [{'path': name, 'secondsBeforeEnd': round((end - mtime) / 1e9, 1)}
            for mtime, name in sorted(rows, reverse=True)[:limit]]


def rebuild_progress(output):
    """Completes each progress document from the journal a crashed or killed app left behind."""
    for journal in sorted(output.rglob('*.journal.jsonl')):
        document = journal.with_name(journal.name.removesuffix('.journal.jsonl') + '.json')
        try:
            value = json.loads(document.read_text()) if document.is_file() else {
                'schema': 'native-visual-source-progress/v1', 'interactions': [], 'screenshots': [],
                'screenshotUptimes': [], 'latestField': {}, 'diagnostic': None, 'failure': None}
            applied = 0
            for raw in journal.read_bytes().split(b'\n')[:-1]:
                line = json.loads(raw)
                # The document already holds every line up to its own last persist.
                if line['uptime'] <= value.get('persistedUptime', -1):
                    continue
                if line['from'] > len(value['interactions']):
                    raise ValueError('The journal does not continue its progress document')
                value['interactions'][line['from']:] = line['interactions']
                for key in ('screenshots', 'screenshotUptimes'):
                    value[key] += line.get(key, [])
                for key in ('latestField', 'diagnostic'):
                    if key in line:
                        value[key] = line[key]
                value.update(stage=line['stage'], persistedUptime=line['uptime'])
                applied += 1
            if applied:
                atomic_json(document, {**value, 'rebuiltFromJournal': True})
        except (OSError, ValueError, KeyError, TypeError) as error:
            print(f'Native progress not rebuilt from {journal.name}: {error}', file=sys.stderr)


def validate_processes(case, rows, scale):
    starts = [row for row in rows if row.get('event') == 'started']
    count = 3 if case == 'generationrecovery' else 2 if case == 'exportrecovery' else 1
    return (len(starts) == count and all(row.get('case') == case and row.get('scale') == scale
            and row.get('restorationIgnored') is True for row in starts))


def run_case(executable, output, case, scale, section=None):
    from workspace_ui_sections import SECTIONS
    if case not in ALL_CASES or scale not in case_scales(case):
        raise ValueError('Unknown native case or scale')
    if (section is None) != (case not in SECTIONS) or (section is not None and section not in SECTIONS[case]):
        raise ValueError('A migrated case runs exactly one of its sections; any other case runs whole')
    if any(name.startswith('NGV_EXAMPLE_') for name in os.environ):
        raise ValueError('Private example inputs cannot enter public native evidence')
    output.mkdir(parents=True, exist_ok=True)
    if any(output.iterdir()):
        raise ValueError('Each native attempt requires a fresh evidence directory')
    identity = json.loads(Path(os.environ['NGV_NATIVE_IDENTITY_FILE']).read_text())
    result = {'schema': 'nexgenvideo/native-case/1', 'case': case, 'scale': scale,
              'completed': False, 'exitCode': None, 'identity': identity, 'screenshots': [], 'events': []}
    if section is not None:
        result['section'] = section
    result_path = output / 'case-result.json'
    atomic_json(result_path, result)
    log_path = output / f'scale-{round(scale * 100)}.log'
    started = time.monotonic()
    wall = time.time()
    code = 1
    try:
        if case == 'generationrecovery':
            from generation_recovery_acceptance import run_generation_recovery
            text, code = run_generation_recovery(executable, output, scale)
            log_path.write_text(text)
        elif case == 'exportrecovery':
            from export_recovery_acceptance import run_export_recovery
            text, code = run_export_recovery(executable, output, scale)
            log_path.write_text(text)
        else:
            if case == 'storyboard':
                from production_structure_fixture import prepare
                prepare(output, scale)
            environment = {**os.environ, 'NGV_WORKSPACE_UI_ACCEPTANCE': '1',
                           'NGV_WORKSPACE_UI_EVIDENCE': str(output.resolve()), 'NGV_WORKSPACE_UI_SCALE': str(scale),
                           'NGV_WORKSPACE_UI_CASE': case, 'NGV_INSPECTOR_UI_ACCEPTANCE': '1'}
            if section is not None:
                environment['NGV_WORKSPACE_UI_SECTION'] = section
            scenario = case if case in {'aienhanced', 'analysis', 'animatedstill', 'appnle', 'captionrevision', 'corefilmreview',
                                        'exportformats', 'filmreview', 'framecontinuation', 'frames', 'genericnle', 'hoststates',
                                        'layeredtimeline', 'mediabrowser', 'medialibrary', 'nativeextension', 'performance',
                                        'performanceroles'} else None
            if scenario and section is not None:
                scenario = case + '.' + section
            with session(Path(executable).parents[2], environment, output, scenario, scale=round(scale * 100)) as client, log_path.open('w') as log:
                if scenario and client is None:
                    raise ValueError(f'The {scenario} case requires the file dialog XCTest from the app producer')
                with subprocess.Popen([str(executable), '-ApplePersistenceIgnoreState', 'YES',
                                       '-AppleLanguages', '(en)', '-AppleLocale', 'en_US'],
                                      stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                                      env=environment) as process:
                    result['processID'] = process.pid
                    atomic_json(result_path, result)
                    try:
                        idle = IDLE_LIMITS.get(case)
                        code = wait_for_native(process, client, timeout_for(case, section), idle=idle,
                                               progress=(lambda: evidence_progress(output)) if idle else None)
                    except subprocess.TimeoutExpired:
                        process.terminate()
                        try:
                            process.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            process.kill(); process.wait(timeout=10)
                        code = 124
                    finally:
                        if process.poll() is None:
                            process.terminate()
                            try:
                                process.wait(timeout=10)
                            except subprocess.TimeoutExpired:
                                process.kill(); process.wait(timeout=10)
            text = log_path.read_text(errors='replace')
        rows = parse_events(text)
        if section is None:
            valid, images = validate_case(case, rows, output, scale)
        else:
            from production_section_evidence import validate_section
            valid, images = validate_section(case, section, rows, output, scale)
        result.update(events=rows, screenshots=images,
                      completed=code == 0 and validate_processes(case, rows, scale) and valid)
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError) as error:
        result['error'] = str(error)
    finally:
        if isinstance(code, int) and code < 0 and 'processID' in result:
            record_crash(output, result['processID'], wall)
        if not result['completed']:
            try:
                result['latestEvidenceWrites'] = latest_writes(output)
            except OSError as error:
                result['latestEvidenceWrites'] = {'error': type(error).__name__}
            rebuild_progress(output)
        result.update(exitCode=code, elapsedSeconds=time.monotonic() - started)
        atomic_json(result_path, result)
    print(json.dumps(result, sort_keys=True))
    return 0 if result['completed'] else 1


def run_batch(executable, output):
    if any(name.startswith('NGV_EXAMPLE_') for name in os.environ):
        raise ValueError('Private example inputs cannot enter public native evidence')
    output.mkdir(parents=True, exist_ok=True)
    if any(output.iterdir()):
        raise ValueError('Batch review requires a fresh evidence directory')
    identity = json.loads(Path(os.environ['NGV_NATIVE_IDENTITY_FILE']).read_text())
    result = {'schema': 'nexgenvideo/native-case/1', 'case': 'generationbatch', 'scale': 0,
              'identity': identity, 'completed': False, 'exitCode': None}
    atomic_json(output / 'case-result.json', result)
    environment = {**os.environ, 'NGV_SELFTEST_GENERATION_BATCH_REVIEW': '1',
                   'NGV_SELFTEST_GENERATION_BATCH_EVIDENCE': str(output.resolve())}
    started = time.monotonic()
    code = 1
    path = output / 'generation-batch-review.log'
    try:
        with path.open('w') as log, subprocess.Popen([str(executable), '-ApplePersistenceIgnoreState', 'YES',
             '-AppleLanguages', '(en)', '-AppleLocale', 'en_US'],
             stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, env=environment) as process:
            try:
                code = process.wait(timeout=BATCH_LIMIT_SECONDS)
            except subprocess.TimeoutExpired:
                process.terminate()
                try: process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill(); process.wait(timeout=10)
                code = 124
        result['completed'] = code == 0 and path.read_text().splitlines().count('SELFTEST_GENERATION_BATCH_REVIEW_OK') == 1
    finally:
        result.update(exitCode=code, elapsedSeconds=time.monotonic() - started)
        atomic_json(output / 'case-result.json', result)
    return 0 if result['completed'] else 1


if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('executable', type=Path); parser.add_argument('output', type=Path)
    args = parser.parse_args()
    raise SystemExit(run_batch(args.executable, args.output))
