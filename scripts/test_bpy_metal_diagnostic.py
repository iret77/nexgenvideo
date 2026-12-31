import base64
import binascii
import copy
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest import mock
import uuid
import zlib

import bpy_metal_diagnostic as diagnostic


class MetalControlTests(unittest.TestCase):
    raw_scene = (b'    private static func acceptanceSceneSource() -> String {\n        """\n'
                 b'        import json\n        text = "line\\\\n"\n        """\n    }')

    @staticmethod
    def raster(uniform=False):
        def chunk(kind, payload):
            return struct.pack('>I', len(payload)) + kind + payload + struct.pack('>I', binascii.crc32(kind + payload) & 0xffffffff)
        rows = []
        for y in range(360):
            row = b'\x60\x70\x80' * 640 if uniform else bytes(value for x in range(640) for value in (x % 256, y % 256, (x + y) % 256))
            rows.append(b'\0' + row)
        return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 640, 360, 8, 2, 0, 0, 0))
                + chunk(b'IDAT', zlib.compress(b''.join(rows))) + chunk(b'IEND', b''))

    @staticmethod
    def supervision(pid=123):
        return dict(pid=pid, timedOut=False, exitCode=0, reaped=True, cleanupErrors=[],
                    startedWall=1000, endedWall=1005, startedMonotonic=100, endedMonotonic=105, elapsedSeconds=5)

    @staticmethod
    def result(executable, bindings, digest, source='a' * 40):
        return dict(schema='nexgenvideo/bpy-metal-control-result/1', scope=diagnostic.SCOPE,
            appSourceSHA=source, sceneSHA256=digest, pid=123, executable=str(executable),
            state='completed', python='3.13.15', bpy='5.2.2', engine='CYCLES', samples=8, metalAsyncPSOCreation='0',
            device='GPU', computeDeviceType='METAL', devices=[dict(type='METAL', name='fixture GPU', use=True)],
            renderCalls=[dict(ordinal=1, line=10, state='returned', enteredWall=1002.1, enteredMonotonic=102.1,
                endedWall=1002.5, endedMonotonic=102.5, device='GPU', engine='CYCLES', samples=8,
                computeDeviceType='METAL', devices=[dict(type='METAL', name='fixture GPU', use=True)])],
            phases=[dict(state=state, wall=1000 + i, monotonic=100 + i)
                    for i, state in enumerate(['loading', 'runtimeLoaded', 'rendering', 'completed'])], **bindings)

    @staticmethod
    def fake_app(base):
        app = base / 'Fixture.app'
        runtime = app / 'Contents/XPCServices/NexGenVideoBpyService0.xpc/Contents/Resources/BpyRuntime'
        (runtime / 'python/bin').mkdir(parents=True)
        (runtime / 'site-packages/bpy').mkdir(parents=True)
        executable = runtime / 'python/bin/python3.13'
        executable.write_bytes(struct.pack('<8I', 0xFEEDFACF, 0x100000c, 0, 2, 1, 24, 0, 0)
                               + struct.pack('<II', 0x1b, 24) + uuid.uuid4().bytes)
        executable.chmod(0o755)
        worker, module = runtime / 'worker.py', runtime / 'site-packages/bpy/__init__.so'
        worker.write_bytes(b'pass\n')
        module.write_bytes(b'original fixture native module')
        with (app / 'Contents/Info.plist').open('wb') as handle:
            plistlib.dump(dict(NGVSourceCommit='a' * 40), handle)
        return app, executable, worker, module

    def test_exact_scene_source_binding_rejects_foreign_and_unsupported_swift(self):
        raw = self.raw_scene
        self.assertEqual(diagnostic.scene_source(raw), b'import json\ntext = "line\\n"')
        for changed in (raw + raw, raw.replace(b'import json', b'\\(interpolation)'),
                        raw.replace(b'        import', b'      import'), raw.replace(b'\\\\n', b'\\n')):
            with self.subTest(changed=changed), self.assertRaises(ValueError):
                diagnostic.scene_source(changed)
        blob = hashlib.sha1(b'blob ' + str(len(raw)).encode() + b'\0' + raw).hexdigest()
        record = dict(path=diagnostic.SOURCE_PATH, encoding='base64', size=len(raw), sha=blob,
                      content=base64.b64encode(raw).decode())
        with mock.patch.dict(os.environ, {'GH_TOKEN': 'fixture-token'}):
            opener = mock.Mock()
            opener.open.return_value = io.BytesIO(json.dumps(record).encode())
            with mock.patch.object(diagnostic.urllib.request, 'build_opener', return_value=opener) as factory:
                self.assertEqual(diagnostic.original_source('a' * 40), (raw, blob))
                self.assertIsInstance(factory.call_args.args[0], diagnostic.SourceRedirect)
                request = opener.open.call_args.args[0]
                self.assertEqual(request.full_url, 'https://api.github.com/repos/iret77/nexgenvideo/contents/'
                                 + diagnostic.SOURCE_PATH + '?ref=' + 'a' * 40)
            for key, value in [('path', 'foreign.swift'), ('encoding', 'raw'), ('size', len(raw) + 1), ('sha', 'b' * 40)]:
                opener = mock.Mock()
                opener.open.return_value = io.BytesIO(json.dumps(dict(record, **{key: value})).encode())
                with self.subTest(key=key), mock.patch.object(diagnostic.urllib.request, 'build_opener',
                        return_value=opener), self.assertRaises(ValueError):
                    diagnostic.original_source('a' * 40)
            with mock.patch.object(diagnostic.urllib.request, 'build_opener') as opener, self.assertRaises(ValueError):
                diagnostic.original_source('../foreign')
            opener.assert_not_called()
            self.assertNotIn('fixture-token', diagnostic.error_text(ValueError('Authorization: Bearer fixture-token')))
        with self.assertRaises(ValueError):
            diagnostic.SourceRedirect().redirect_request(None, None, 302, '', {}, 'https://foreign.invalid')
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'source.json'
            with mock.patch.object(diagnostic, 'original_source', return_value=(raw, blob)):
                diagnostic.prefetch_source('a' * 40, path)
            self.assertEqual(diagnostic.source_input('a' * 40, path), (raw, blob))
            original = json.loads(path.read_text())
            for key, value in [('sourceSHA', 'b' * 40), ('path', 'foreign.swift'), ('blobSHA', 'c' * 40)]:
                path.write_text(json.dumps(dict(original, **{key: value})))
                with self.subTest(key=key), self.assertRaises(ValueError):
                    diagnostic.source_input('a' * 40, path)
        compile(diagnostic.CHILD, '<metal-control-child>', 'exec')
        current = (Path(__file__).resolve().parents[1] / diagnostic.SOURCE_PATH).read_bytes()
        historical = subprocess.check_output(['git', 'show',
            '33669db17cd4d5e7c0524e3223137a13303a5dd7:' + diagnostic.SOURCE_PATH], timeout=30)
        self.assertEqual(hashlib.sha256(historical).hexdigest(),
                         'c822ca4f2883afa8adc4d09bf2b8f4a89d6cda0ef5486623867ec247e8ddd3b8')
        self.assertTrue(diagnostic.scene_source(historical))
        self.assertNotIn(b'func acceptanceSceneSource()', current)
        with self.assertRaisesRegex(ValueError, 'one original acceptance scene required'):
            diagnostic.scene_source(current)
        workflow = (Path(__file__).resolve().parents[1] / '.github/workflows/bpy-runtime-acceptance.yml').read_text()
        control_name = '- name: Capture the exact scene outside the sandbox as diagnostic evidence'
        first_native = '- name: Prove deterministic deletion during native directory accounting'
        block = workflow.split(control_name, 1)[1].split(first_native, 1)[0]
        self.assertIn("inputs.runtime_run_id != '' && inputs.app_artifact_id != ''", block)
        self.assertNotIn('failure()', block)
        self.assertLess(workflow.index(control_name), workflow.index(first_native))
        self.assertLess(workflow.index(first_native), workflow.index('- name: Prove pre-lease and post-exec host-crash cleanup'))
        self.assertLess(workflow.index(first_native), workflow.index('- name: Run real bpy acceptance'))
        self.assertLess(workflow.index(first_native), workflow.index('- name: Prove both sandbox boundary'))
        self.assertIn('trap finish_control EXIT', block)
        self.assertIn('control-residual-processes.log', block)
        self.assertIn('codesign --verify --deep --strict', block)
        self.assertIn('-I -B -S scripts/bpy_metal_diagnostic.py', block)
        self.assertIn('--source-input', block)
        self.assertIn('control=$!', block)
        self.assertIn('wait "$control"', block)
        self.assertRegex(block, r'control-supervisor\.log" 2>&1 &\n\s*control=\$!\n\s*wait "\$control"\n\s*control=\n')
        self.assertRegex(block, r'control-source-fetch\.log" 2>&1 &\n(?:.*\n)*?\s*PY\n\s*control=\$!\n\s*wait "\$control"\n\s*control=\n')
        self.assertIn('kill -TERM "$control"', block)
        self.assertIn("trap 'cancel_control 130' INT", block)
        self.assertIn("trap 'cancel_control 143' TERM", block)
        self.assertIn('control-signature-before.log', block)
        self.assertIn('control-signature-before.log" 2>&1 || before=$?', block)
        self.assertIn('control-signature-before.status', block)
        finish = block.split('finish_control() {', 1)[1].split('cancel_control() {', 1)[0]
        self.assertIn('codesign --verify --deep --strict', finish)
        self.assertIn('control-signature-after.log" 2>&1 || result=1', finish)
        self.assertLess(block.index('control-signature-before.log'), block.index('-I -B -S scripts/bpy_metal_diagnostic.py'))
        self.assertNotIn('continue-on-error', block)
        self.assertEqual(diagnostic.group_rows(b'123 123 Z\n', 123), [dict(pid=123, pgid=123, state='Z')])
        for raw in (b'123 456 Z\n', b'1 123 Z\n', b'123 123 Z\n123 123 Z\n',
                    b'123 123 Z foreign-name\n', b'123 123 ?\n', b'x' * 65537,
                    b''.join(('%d 123 S\n' % pid).encode() for pid in range(123, 380))):
            with self.subTest(groupBytes=len(raw)), self.assertRaises(ValueError):
                diagnostic.group_rows(raw, 123)

    def test_success_requires_real_gpu_png_and_bound_source(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / 'outputs').mkdir()
            image = self.raster()
            (root / 'outputs/render.png').write_bytes(image)
            source, digest, executable = 'a' * 40, 'b' * 64, Path('/original/python3.13')
            bindings = dict(workerSHA256='c' * 64, nativeModule='/original/bpy/__init__.so', bpyModuleSHA256='d' * 64)
            receipt = self.result(executable, bindings, digest)
            supervision = self.supervision()
            def verdict(result=receipt, control=supervision):
                (root / 'result.json').write_text(json.dumps(result))
                return diagnostic.verdict(root, control, source, digest, executable, bindings)
            good = verdict()
            self.assertEqual(good['status'], 'gpuBranchCompletedDiagnosticOnly')
            self.assertEqual(good['childState'], 'completed')
            self.assertEqual([p['seconds'] for p in good['phaseDurations']], [1, 1, 1, 2])
            self.assertEqual(good['child']['devices'], receipt['devices'])
            cpu = copy.deepcopy(receipt)
            cpu['device'] = cpu['renderCalls'][0]['device'] = 'CPU'
            self.assertEqual(verdict(cpu)['status'], 'cpuFallbackNotGPUProof')
            repeated = copy.deepcopy(receipt)
            first = repeated['renderCalls'][0]
            first.update(state='raised', endedWall=1002.2, endedMonotonic=102.2,
                         error='RuntimeError', message='fixture GPU failed')
            second = copy.deepcopy(receipt['renderCalls'][0])
            second.update(ordinal=2, line=20, enteredWall=1002.3, enteredMonotonic=102.3)
            repeated['renderCalls'].append(second)
            self.assertEqual(verdict(repeated)['status'], 'invalidReceipt')
            for key, value in [('enteredMonotonic', float('nan')), ('enteredWall', float('inf')),
                               ('endedMonotonic', 106), ('line', 0), ('ordinal', 2), ('devices', [{}]),
                               ('samples', True), ('state', 'invented')]:
                changed = copy.deepcopy(receipt)
                changed['renderCalls'][0][key] = value
                with self.subTest(renderField=key):
                    self.assertEqual(verdict(changed)['status'], 'invalidReceipt')
            late = copy.deepcopy(receipt)
            late['phases'][-1]['monotonic'] = supervision['endedMonotonic'] + 1
            self.assertEqual(verdict(late)['status'], 'invalidReceipt')
            for key, value in [('scope', 'product-acceptance'), ('appSourceSHA', 'c' * 40), ('sceneSHA256', 'd' * 64),
                               ('pid', 456), ('executable', '/foreign/python'), ('state', 'loading'),
                               ('python', '3.12'), ('bpy', '5.3'), ('engine', 'BLENDER_EEVEE'), ('samples', 1),
                               ('workerSHA256', 'e' * 64), ('nativeModule', '/foreign/bpy.so'),
                               ('bpyModuleSHA256', 'f' * 64), ('computeDeviceType', 'NONE'), ('devices', [])]:
                with self.subTest(key=key):
                    self.assertEqual(verdict(dict(receipt, **{key: value}))['status'], 'invalidReceipt')
            for flag in (None, '1'):
                self.assertEqual(verdict(dict(receipt, metalAsyncPSOCreation=flag))['status'], 'invalidReceipt')
            ended = verdict(control=dict(supervision, timedOut=True))
            self.assertEqual(ended['status'], 'timedOutAfterCompletion')
            self.assertEqual(ended['childState'], 'completed')
            rendering = dict(receipt, state='rendering', phases=receipt['phases'][:3])
            self.assertEqual(verdict(rendering, dict(supervision, timedOut=True))['status'], 'timedOutDuringRender')
            active = copy.deepcopy(rendering)
            active['renderCalls'][0]['state'] = 'entered'
            for key in ('endedWall', 'endedMonotonic'):
                del active['renderCalls'][0][key]
            observed = verdict(active, dict(supervision, timedOut=True))
            self.assertEqual(observed['status'], 'timedOutDuringRender')
            self.assertEqual(observed['child']['renderCalls'][0]['device'], 'GPU')
            before_call = dict(rendering, renderCalls=[])
            self.assertEqual(verdict(before_call, dict(supervision, timedOut=True))['child']['renderCalls'], [])
            failed = dict(receipt, state='failed', phases=receipt['phases'][:3] + [dict(state='failed', wall=1003, monotonic=103)])
            failure = verdict(failed, dict(supervision, timedOut=True))
            self.assertEqual(failure['status'], 'timedOutAfterFailure')
            self.assertEqual(failure['childState'], 'failed')
            self.assertEqual(diagnostic.exit_status(dict(failure, supervision=supervision)), 0)
            for error, expected in [('SceneObservationFailed', 'observationFailed'), ('RuntimeError', 'processFailed')]:
                result = verdict(dict(failed, error=error), dict(supervision, exitCode=1))
                self.assertEqual(result['status'], expected)
                self.assertEqual(diagnostic.exit_status(dict(result, supervision=supervision)), 0)
            self.assertEqual(verdict(control=dict(supervision, exitCode=1))['status'], 'processFailedAfterCompletion')
            self.assertEqual(verdict(control=dict(supervision, reaped=False))['status'], 'processFailedAfterCompletion')
            self.assertEqual(diagnostic.exit_status(dict(status='timedOutDuringRender', supervision=supervision)), 0)
            self.assertEqual(diagnostic.exit_status(dict(status='processFailed', supervision=dict(supervision, reaped=False))), 1)
            self.assertEqual(diagnostic.exit_status(dict(status='processFailed', supervision=dict(supervision, cleanupErrors=['failure']))), 1)
            for changed in (self.raster(uniform=True), image[:33], image[:-1], image + b'trailing', image[:50] + b'changed' + image[57:]):
                with self.subTest(length=len(changed)):
                    (root / 'outputs/render.png').write_bytes(changed)
                    self.assertEqual(verdict()['status'], 'invalidImage')
            (root / 'outputs/render.png').write_bytes(image)
            with mock.patch.object(diagnostic, 'image_bytes', side_effect=diagnostic.ControlCancelled(15)), self.assertRaises(diagnostic.ControlCancelled):
                verdict()

    def test_exact_scene_trace_records_gpu_failure_cpu_fallback_and_restores_observers(self):
        namespace = {}
        exec(diagnostic.SCENE_TRACE, namespace)
        source = (b'side_effects.append("before")\ntry:\n    bpy.ops.render.render(write_still=True)\n'
                  b'except Exception:\n    bpy.context.scene.cycles.device = "CPU"\n'
                  b'    bpy.ops.render.render(write_still=True)\nside_effects.append("after")\n')
        digest = hashlib.sha256(source).hexdigest()
        for mode in ('gpu-success', 'cpu-fallback', 'both-fail', 'observer-fail'):
            with self.subTest(mode=mode):
                cycles = SimpleNamespace(device='GPU', samples=8)
                preferences = SimpleNamespace(compute_device_type='METAL',
                    devices=[SimpleNamespace(type='METAL', name='fixture GPU', use=True)])
                bpy = SimpleNamespace(context=SimpleNamespace(scene=SimpleNamespace(cycles=cycles,
                    render=SimpleNamespace(engine='CYCLES')), preferences=SimpleNamespace(addons={
                    'cycles': SimpleNamespace(preferences=preferences)})))
                calls, saved, effects, receipt = [], [], [], {}
                def render(*, write_still):
                    self.assertTrue(write_still)
                    self.assertEqual(saved[-1]['renderCalls'][-1]['state'], 'entered')
                    self.assertEqual(saved[-1]['renderCalls'][-1]['device'], cycles.device)
                    calls.append(cycles.device)
                    if mode == 'both-fail' or mode == 'cpu-fallback' and cycles.device == 'GPU':
                        raise RuntimeError('fixture render failed')
                bpy.ops = SimpleNamespace(render=SimpleNamespace(render=render))
                def persist():
                    if mode == 'observer-fail':
                        raise OSError('fixture receipt write failed')
                    saved.append(copy.deepcopy(receipt))
                previous = sys.gettrace()
                def prior_trace(*_args):
                    return None
                try:
                    sys.settrace(prior_trace)
                    with mock.patch.object(namespace['faulthandler'], 'dump_traceback_later') as dump, \
                         mock.patch.object(namespace['faulthandler'], 'cancel_dump_traceback_later') as cancel:
                        expected = (namespace['SceneObservationFailed'] if mode == 'observer-fail'
                                    else RuntimeError if mode == 'both-fail' else None)
                        def execute():
                            namespace['observe_scene'](source, dict(bpy=bpy, side_effects=effects), bpy, receipt, persist)
                        if expected:
                            with self.assertRaises(expected):
                                execute()
                        else:
                            execute()
                        dump.assert_called_once_with(20, repeat=True, file=sys.stderr, exit=False)
                        cancel.assert_called_once_with()
                        self.assertIs(sys.gettrace(), prior_trace)
                finally:
                    sys.settrace(previous)
                self.assertEqual(hashlib.sha256(source).hexdigest(), digest)
                if mode == 'observer-fail':
                    self.assertEqual(calls, [])
                    self.assertEqual(cycles.device, 'GPU')
                    self.assertEqual(effects, ['before'])
                    continue
                fallback = mode != 'gpu-success'
                self.assertEqual(calls, ['GPU', 'CPU'] if fallback else ['GPU'])
                self.assertEqual(effects, ['before'] if mode == 'both-fail' else ['before', 'after'])
                observed = receipt['renderCalls']
                self.assertEqual([c['state'] for c in observed],
                    ['raised', 'raised' if mode == 'both-fail' else 'returned'] if fallback else ['returned'])
                self.assertEqual([c['line'] for c in observed], [3, 6] if fallback else [3])
                self.assertEqual([c['ordinal'] for c in observed], list(range(1, len(observed) + 1)))
                self.assertEqual([c['device'] for c in observed], calls)
                for call in observed:
                    self.assertLessEqual(call['enteredMonotonic'], call['endedMonotonic'])
                    self.assertEqual(call['samples'], 8)
                    self.assertEqual(call['computeDeviceType'], 'METAL')
                if fallback:
                    self.assertEqual(observed[0]['error'], 'RuntimeError')

    def test_owned_control_has_empty_stdin_sanitized_env_bounded_output_and_reaps_on_timeout(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch.dict(os.environ,
                {'GH_TOKEN': 'fixture-token', 'PROVIDER_SECRET': 'fixture-secret', 'ANTHROPIC_API_KEY': 'fixture-api',
                 'CYCLES_METAL_ASYNC_PSO_CREATION': '1'}):
            base = Path(folder)
            environment = diagnostic.environment(base)
            self.assertEqual(set(environment), {'USER', 'CYCLES_METAL_ASYNC_PSO_CREATION', 'HOME', 'TMPDIR', 'LANG', 'BLENDER_USER_CONFIG', 'BLENDER_USER_SCRIPTS', 'BLENDER_USER_DATAFILES'})
            self.assertEqual(environment['USER'], 'nexgenvideo')
            self.assertEqual(environment['CYCLES_METAL_ASYNC_PSO_CREATION'], '0')
            popen, killpg, select = subprocess.Popen, os.killpg, diagnostic.selectors.DefaultSelector.select
            original_mask = signal.pthread_sigmask(signal.SIG_BLOCK, set())
            snapshot_root = base / 'group-inspection'
            snapshot_root.mkdir()
            child = popen([sys.executable, '-I', '-c', 'pass'], stdin=subprocess.DEVNULL,
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True, env=environment)
            try:
                deadline = time.monotonic() + 5
                while not diagnostic.leader_exited(child.pid) and time.monotonic() < deadline:
                    time.sleep(.01)
                self.assertTrue(diagnostic.leader_exited(child.pid))
                rows = diagnostic.group_snapshot(child.pid, snapshot_root)
                self.assertEqual(len(rows), 1)
                self.assertEqual(rows[0]['pid'], child.pid)
                self.assertTrue(rows[0]['state'].startswith('Z'))
                inspection = json.loads((snapshot_root / 'group-inventory.json').read_text())
                self.assertNotIn('-A', inspection['command'])
                selection = ['-x', '-g'] if sys.platform == 'darwin' else ['-s']
                self.assertEqual(inspection['command'], ['/bin/ps', *selection, str(child.pid), '-o', 'pid=,pgid=,state='])
            finally:
                if child.poll() is None:
                    child.kill()
                child.wait(timeout=5)
            grandchild_wait = ("import pathlib,time\nend = time.monotonic() + 30\n"
                               "while not pathlib.Path('finish-grandchild').exists() and time.monotonic() < end: time.sleep(.02)")
            grandchild_code = ("import os,subprocess,sys;from pathlib import Path;"
                               f"p=subprocess.Popen([sys.executable,'-I','-c',{grandchild_wait!r}],stdin=subprocess.DEVNULL);"
                               "Path('grandchild.part').write_text(str(p.pid));os.replace('grandchild.part','grandchild.pid');"
                               "print('grandchild-ready',flush=True)")
            inspect_group = diagnostic.group_snapshot
            cases = [
                ('output', "import os,sys;assert sys.stdin.buffer.read()==b'';assert os.environ['USER']=='nexgenvideo';assert os.environ['CYCLES_METAL_ASYNC_PSO_CREATION']=='0';assert all(k not in os.environ for k in ['GH_TOKEN','PROVIDER_SECRET','ANTHROPIC_API_KEY']);sys.stdout.buffer.write(b'x'*(5*1024*1024))", 5),
                ('timeout', 'import time;time.sleep(30)', .15),
                ('cancel', 'import time;time.sleep(30)', 5),
                ('real-signal', 'import time;time.sleep(30)', 5),
                ('liveness-interrupt', 'pass', 5),
                ('selector-start', 'import time;time.sleep(30)', 5),
                ('reap-failure', 'import time;time.sleep(30)', .15),
                ('zombie-permission', 'pass', 5),
                ('exiting-permission', 'import time;time.sleep(.6)', .15),
                ('grandchild', grandchild_code, 2),
                ('grandchild-permission', grandchild_code, 2)]
            for name, code, timeout in cases:
                root = base / name
                root.mkdir()
                created, signals, grandchild = [], [], {}
                permission_denied = []
                def start(*args, **kwargs):
                    self.assertTrue({signal.SIGINT, signal.SIGTERM}.issubset(signal.pthread_sigmask(signal.SIG_BLOCK, set())))
                    child = popen(*args, **kwargs)
                    created.append(child)
                    self.assertEqual(kwargs['stdin'], subprocess.DEVNULL)
                    self.assertTrue(kwargs['start_new_session'])
                    return child
                def send_group(pid, sig):
                    self.assertTrue({signal.SIGINT, signal.SIGTERM}.issubset(signal.pthread_sigmask(signal.SIG_BLOCK, set())))
                    signals.append((pid, sig))
                    if name in ('grandchild-permission', 'zombie-permission', 'exiting-permission'):
                        permission_denied.append(pid)
                        raise PermissionError('fixture group signal denied')
                    try:
                        return killpg(pid, sig)
                    except PermissionError:
                        permission_denied.append(pid)
                        raise
                def snapshot(pid, output):
                    self.assertEqual(pid, created[0].pid)
                    self.assertEqual(output, root)
                    self.assertTrue(diagnostic.leader_exited(pid))
                    if name not in ('grandchild-permission', 'zombie-permission', 'exiting-permission'):
                        with mock.patch.object(diagnostic.subprocess, 'Popen', popen):
                            return inspect_group(pid, output)
                    rows = [dict(pid=pid, pgid=pid, state='Z')]
                    if name == 'grandchild-permission':
                        os.kill(grandchild['pid'], 0)
                        self.assertEqual(os.getpgid(grandchild['pid']), pid)
                        rows.append(dict(pid=grandchild['pid'], pgid=pid, state='S'))
                    return rows
                def observe(selector, wait):
                    events = select(selector, wait)
                    marker = root / 'grandchild.pid'
                    if marker.exists() and not grandchild:
                        pid = int(marker.read_text())
                        self.assertEqual(os.getpgid(pid), created[0].pid)
                        grandchild.update(pid=pid)
                    return events
                try:
                    with mock.patch.object(diagnostic.subprocess, 'Popen', side_effect=start), \
                         mock.patch.object(diagnostic.os, 'killpg', side_effect=send_group), \
                         mock.patch.object(diagnostic, 'group_snapshot', side_effect=snapshot) as group_snapshot, \
                         mock.patch.object(popen, 'poll', side_effect=AssertionError('leader must stay unreaped')):
                        if name == 'cancel':
                            error = KeyboardInterrupt
                            with mock.patch.object(diagnostic.selectors.DefaultSelector, 'select', side_effect=error), self.assertRaises(error):
                                diagnostic.run_bounded([sys.executable, '-I', '-c', code], environment, root, root / 'process.log', timeout)
                        elif name == 'real-signal':
                            previous = signal.signal(signal.SIGTERM, diagnostic.cancel)
                            thread_id = threading.get_ident()
                            timer = threading.Timer(.5, lambda: signal.pthread_kill(thread_id, signal.SIGTERM))
                            started = time.monotonic()
                            try:
                                timer.start()
                                with self.assertRaises(diagnostic.ControlCancelled):
                                    diagnostic.run_bounded([sys.executable, '-I', '-c', code], environment, root, root / 'process.log', timeout)
                                self.assertLess(time.monotonic() - started, 2)
                            finally:
                                timer.cancel()
                                timer.join(timeout=2)
                                signal.signal(signal.SIGTERM, previous)
                        elif name == 'liveness-interrupt':
                            waitid = os.waitid
                            def interrupt_once(*args):
                                liveness.side_effect = waitid
                                raise diagnostic.ControlCancelled(15)
                            with mock.patch.object(diagnostic.os, 'waitid', side_effect=interrupt_once) as liveness, self.assertRaises(diagnostic.ControlCancelled):
                                diagnostic.run_bounded([sys.executable, '-I', '-c', code], environment, root, root / 'process.log', timeout)
                        elif name == 'selector-start':
                            with mock.patch.object(diagnostic.selectors, 'DefaultSelector', side_effect=RuntimeError), self.assertRaises(RuntimeError):
                                diagnostic.run_bounded([sys.executable, '-I', '-c', code], environment, root, root / 'process.log', timeout)
                        elif name == 'reap-failure':
                            with mock.patch.object(popen, 'wait', side_effect=subprocess.TimeoutExpired('fixture', 5)), self.assertRaises(subprocess.TimeoutExpired):
                                diagnostic.run_bounded([sys.executable, '-I', '-c', code], environment, root, root / 'process.log', timeout)
                        elif name == 'grandchild-permission':
                            with mock.patch.object(diagnostic.selectors.DefaultSelector, 'select', observe), self.assertRaisesRegex(RuntimeError, 'live or unknown members'):
                                diagnostic.run_bounded([sys.executable, '-I', '-c', code], environment, root, root / 'process.log', timeout)
                            self.assertIn('pid', grandchild)
                            os.kill(grandchild['pid'], 0)
                        elif name == 'grandchild':
                            with mock.patch.object(diagnostic.selectors.DefaultSelector, 'select', observe):
                                result = diagnostic.run_bounded([sys.executable, '-I', '-c', code], environment, root, root / 'process.log', timeout)
                            self.assertTrue(result['timedOut'])
                            self.assertEqual(result['exitCode'], 0)
                            self.assertIn('pid', grandchild)
                            deadline = time.monotonic() + 5
                            while time.monotonic() < deadline:
                                try:
                                    os.kill(grandchild['pid'], 0)
                                except ProcessLookupError:
                                    break
                                time.sleep(.01)
                            with self.assertRaises(ProcessLookupError):
                                os.kill(grandchild['pid'], 0)
                        else:
                            result = diagnostic.run_bounded([sys.executable, '-I', '-c', code], environment, root, root / 'process.log', timeout)
                            self.assertEqual(result['timedOut'], name in ('timeout', 'exiting-permission'))
                            if name == 'output':
                                self.assertEqual(result['exitCode'], 0)
                                self.assertEqual(result['bytes'], 4 * 1024 * 1024)
                                self.assertEqual(result['discardedBytes'], 1024 * 1024)
                            if name == 'zombie-permission':
                                self.assertEqual(result['groupKill'], 'zombieOnly')
                                self.assertEqual(result['cleanupErrors'], [])
                                self.assertEqual(diagnostic.exit_status(dict(status='gpuBranchCompletedDiagnosticOnly', supervision=result)), 0)
                        if permission_denied:
                            self.assertEqual(permission_denied, [created[0].pid])
                            group_snapshot.assert_called_once_with(created[0].pid, root)
                        else:
                            group_snapshot.assert_not_called()
                    self.assertEqual(len(created), 1)
                    self.assertEqual(signal.pthread_sigmask(signal.SIG_BLOCK, set()), original_mask)
                    self.assertIn((created[0].pid, signal.SIGKILL), signals)
                    supervision = json.loads((root / 'supervision.json').read_text())
                    self.assertEqual(supervision['reaped'], name != 'reap-failure')
                    if permission_denied and name != 'grandchild-permission':
                        self.assertEqual(supervision['groupKill'], 'zombieOnly')
                    if name == 'reap-failure':
                        self.assertEqual(diagnostic.exit_status(dict(status='processFailed', supervision=supervision)), 1)
                    if name == 'grandchild-permission':
                        self.assertEqual(supervision['groupKill'], 'failed')
                        self.assertTrue(supervision['cleanupErrors'])
                        self.assertEqual(diagnostic.exit_status(dict(status='processFailed', supervision=supervision)), 1)
                finally:
                    (root / 'finish-grandchild').touch()
                    for child in created:
                        if child.poll() is None:
                            child.kill()
                        child.wait(timeout=5)
                    if grandchild:
                        deadline = time.monotonic() + 5
                        while time.monotonic() < deadline:
                            try:
                                os.kill(grandchild['pid'], 0)
                            except ProcessLookupError:
                                break
                            time.sleep(.02)
                        else:
                            self.fail("The owned fixture grandchild did not exit")

            raw = self.raw_scene
            blob = hashlib.sha1(b'blob ' + str(len(raw)).encode() + b'\0' + raw).hexdigest()
            for mutate in (False, True):
                fixture = base / ('mutated-app' if mutate else 'bound-app')
                fixture.mkdir()
                app, executable, worker, module = self.fake_app(fixture)
                output = fixture / 'evidence/control'
                source_input = fixture / 'original-source.json'
                with mock.patch.object(diagnostic, 'original_source', return_value=(raw, blob)):
                    diagnostic.prefetch_source('a' * 40, source_input)
                seen = {}
                def run(command, env, root, log):
                    config = json.loads((root / 'control.json').read_text())
                    self.assertEqual(command, [str(executable), '-I', '-B', '-S', '-u', str(root / 'control.py'), str(root / 'control.json')])
                    scratch = Path(env['HOME']).parent
                    self.assertEqual(env, diagnostic.environment(scratch))
                    self.assertTrue(all(not Path(value).is_relative_to(output) for key, value in env.items() if key != 'LANG'))
                    for index in range(300):
                        (scratch / 'tmp' / str(index)).write_bytes(b'cache')
                    seen['scratch'] = scratch
                    bindings = {k: config[k] for k in ('workerSHA256', 'nativeModule', 'bpyModuleSHA256')}
                    result = self.result(executable, bindings, config['sceneSHA256'])
                    (root / 'result.json').write_text(json.dumps(result))
                    (root / 'outputs/render.png').write_bytes(self.raster())
                    supervision = self.supervision()
                    (root / 'supervision.json').write_text(json.dumps(supervision))
                    if mutate:
                        worker.write_bytes(b'changed fixture worker')
                    return supervision
                with mock.patch.object(diagnostic, 'run_bounded', side_effect=run):
                    result = diagnostic.collect(app, output, 'a' * 40, source_input)
                self.assertEqual(diagnostic.exit_status(result), int(mutate))
                if mutate:
                    self.assertIn('original runtime bytes or inventory changed', result['errorMessage'])
                else:
                    self.assertEqual(result['status'], 'gpuBranchCompletedDiagnosticOnly')
                    self.assertEqual(result['diagnosticVariant'], 'metal-synchronous-pso')
                    self.assertEqual(result['child']['metalAsyncPSOCreation'], '0')
                    self.assertTrue(result['runtimeUnchanged'])
                    self.assertEqual(result['workerSHA256'], hashlib.sha256(worker.read_bytes()).hexdigest())
                    self.assertEqual(result['bpyModuleSHA256'], hashlib.sha256(module.read_bytes()).hexdigest())
                self.assertTrue(result['scratchInventory']['capped'])
                self.assertLessEqual(result['scratchInventory']['observedEntries'], 256)
                self.assertTrue(result['scratchRemoved'])
                self.assertFalse(seen['scratch'].exists())
                text = ' '.join(result['differences'])
                for term in ('RLIMIT', 'APFS', 'warm-probe', 'descriptor', 'pycache', 'save_as_mainfile', 'Metal cache'):
                    self.assertIn(term, text)


if __name__ == '__main__':
    unittest.main()
