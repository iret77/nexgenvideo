"""Run one Blender scene scope, and the host-crash check, on the app of a verified image."""
import argparse
import ctypes
import errno
import os
from pathlib import Path
import plistlib
import re
import signal
import subprocess
import sys
import time

from retained_app_test_products import require, write
from signed_scene_history import INSTALLED, execute_history, scene_command

sys.path.insert(0, str(Path(__file__).resolve().parent / 'external-gui'))
from acceptance import tree_sha256

SERVICE = r'Contents/XPCServices/NexGenVideoBpyService[01]\.xpc/Contents/'
SUPERVISOR = re.compile(SERVICE + r'MacOS/NexGenVideoBpySupervisor')
WORKER = re.compile(SERVICE + r'Resources/BpyRuntime/python/bin/python3\.13')
SANDBOX_PATH_FILTER = 1
SANDBOX_NO_REPORT = 0x40000000


class ResourceUsage(ctypes.Structure):
    _fields_ = [('uuid', ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in (
        'user', 'system', 'idle_wakeups', 'interrupt_wakeups', 'pageins', 'wired', 'resident', 'footprint',
        'start', 'exit')]


class Processes:
    """Kernel view of processes outside the app; a PID counts only together with its start time."""

    def __init__(self):
        self.libc = ctypes.CDLL(None, use_errno=True)
        self.libc.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_void_p]
        self.libc.proc_listchildpids.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_int]
        self.libc.proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64, ctypes.c_void_p, ctypes.c_int]
        self.libc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
        # sandbox_check is variadic after its third argument, which has its own calling convention on arm64.
        self.sandbox = ctypes.CDLL('/usr/lib/system/libsystem_sandbox.dylib', use_errno=True).sandbox_check
        self.sandbox.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int]

    def children(self, pid):
        values = (ctypes.c_int * 64)()
        count = self.libc.proc_listchildpids(pid, values, ctypes.sizeof(values))
        require(0 <= count < len(values), 'The child process list is unavailable')
        return list(values[:count])

    def start(self, pid):
        value = ResourceUsage()
        if self.libc.proc_pid_rusage(pid, 0, ctypes.byref(value)):
            code = ctypes.get_errno()
            if code == errno.ESRCH:
                return None
            raise OSError(code, 'Cannot read the process start time')
        return value.start

    def identity(self, pid):
        before = self.start(pid)
        info, path = ctypes.create_string_buffer(64), ctypes.create_string_buffer(4096)
        if before is None or self.libc.proc_pidinfo(pid, 13, 1, info, len(info)) != len(info):
            return None
        words = (ctypes.c_uint32 * 16).from_buffer_copy(info)
        zombie = words[3] == 5
        if words[0] != pid or zombie or self.libc.proc_pidpath(pid, path, len(path)) <= 0 or self.start(pid) != before:
            return None
        return dict(pid=pid, parent=words[1], start=before, executable=path.value.decode())

    def running(self, executable):
        listing = subprocess.check_output(['ps', '-axo', 'pid=,command='], text=True, timeout=10)
        found = [self.identity(int(line.split(None, 1)[0])) for line in listing.splitlines() if str(executable) in line]
        return [value for value in found if value and value['executable'] == str(executable)]

    def denied(self, pid, operation, path=None):
        kind = SANDBOX_NO_REPORT | (SANDBOX_PATH_FILTER if path else 0)
        arguments = [ctypes.c_char_p(os.fsencode(path))] if path else []
        result = self.sandbox(pid, operation.encode(), kind, *arguments)
        require(result in (0, 1), f'The sandbox state of {operation} is unavailable')
        return result == 1


def find_worker(processes, host, installed):
    for pid in processes.children(host['pid']):
        supervisor = processes.identity(pid)
        if not supervisor or not SUPERVISOR.fullmatch(relative(supervisor, installed)):
            continue
        for child in processes.children(pid):
            worker = processes.identity(child)
            if worker and WORKER.fullmatch(relative(worker, installed)):
                return supervisor, worker
    return None


def relative(process, installed):
    path = Path(process['executable'])
    return str(path.relative_to(installed)) if path.is_relative_to(installed) else ''


def inspect_sandbox(processes, supervisor, worker, outside):
    """The worker and its sandboxed service must be refused what this unconfined process may do."""
    service = processes.running(Path(supervisor['executable']).with_name('NexGenVideoBpyService'))
    require(len(service) == 1, 'The Blender service of this worker is not running exactly once')
    checks = dict(service=[('network-outbound', None), ('file-read-data', outside), ('file-write-data', outside)],
                  worker=[('network-outbound', None), ('process-fork', None), ('signal', None),
                          ('file-read-data', outside), ('file-write-data', outside), ('process-exec*', Path('/bin/sh'))])
    result = {}
    for role, process in (('service', service[0]), ('worker', worker)):
        require(not processes.denied(process['pid'], 'file-read-data', process['executable']),
                'The sandbox query does not see the access the ' + role + ' has')
        for operation, path in checks[role]:
            require(not processes.denied(os.getpid(), operation, path), f'The unconfined control was refused {operation}')
            result[role + ' ' + operation] = processes.denied(process['pid'], operation, path)
    require(all(result.values()), 'Blender is not confined: '
            + ', '.join(name for name, refused in result.items() if not refused))
    return result


def verify_host_crash(installed, root, evidence, processes, find_timeout=120, exit_timeout=10):
    native = evidence / 'host-crash'
    native.mkdir()
    outside = (root / 'outside-the-sandbox').resolve()
    outside.write_text('not for the worker')
    args, child = scene_command(installed, root / 'crash-home', native, 'scene-history')
    owned = []
    with (native / 'runtime.log').open('xb') as stdout, (native / 'runtime-stderr.log').open('xb') as stderr:
        process = subprocess.Popen(args, env=child, stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr)
        try:
            host, pair = dict(pid=process.pid), None
            deadline = time.monotonic() + find_timeout
            while pair is None:
                require(process.poll() is None, 'The app ended before a Blender worker ran')
                require(time.monotonic() < deadline, 'No Blender worker appeared')
                pair = find_worker(processes, host, installed)
                if pair is None:
                    time.sleep(.01)
            owned = list(pair)
            supervisor, worker = pair
            # A stopped worker cannot end by itself, so only its supervisor can remove it.
            os.kill(worker['pid'], signal.SIGSTOP)
            require(processes.identity(worker['pid']) == worker, 'The Blender worker ended before the crash')
            refused = inspect_sandbox(processes, supervisor, worker, outside)
            require(all(processes.identity(value['pid']) == value for value in owned),
                    'The Blender worker ended before the crash')
            process.kill()
            code = process.wait(timeout=5)
            require(code == -signal.SIGKILL, f'The app exited with {code} instead of crashing')
            crashed = time.monotonic()
            while remaining := [value for value in owned if processes.identity(value['pid']) == value]:
                require(time.monotonic() - crashed < exit_timeout,
                        'Blender processes survived the app: ' + ', '.join(value['executable'] for value in remaining))
                time.sleep(.01)
            result = dict(hostPID=process.pid, supervisor=supervisor, worker=worker, sandboxRefusals=refused,
                          cleanupSeconds=time.monotonic() - crashed)
            write(native / 'host-crash.json', result)
            return result
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=5)
            for value in owned:
                if processes.identity(value['pid']) == value:
                    os.kill(value['pid'], signal.SIGKILL)


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument('app', type=Path)
    parser.add_argument('--scope', choices=('scene-history', 'scene-editing'), required=True)
    parser.add_argument('--source-sha', required=True)
    parser.add_argument('--work', type=Path, required=True)
    args = parser.parse_args()
    evidence = args.work / 'evidence'
    evidence.mkdir(parents=True)
    require(not INSTALLED.exists() and not INSTALLED.is_symlink(), 'Installation destination is occupied')
    tree = tree_sha256(args.app)
    subprocess.run(['ditto', args.app, INSTALLED], check=True)
    require(tree_sha256(INSTALLED) == tree, 'The installed app differs from the verified app')
    with (INSTALLED / 'Contents/Info.plist').open('rb') as stream:
        require(plistlib.load(stream).get('NGVSourceCommit') == args.source_sha, 'The app has a different source')
    subprocess.run(['codesign', '--verify', '--deep', '--strict', INSTALLED], check=True)
    result = dict(appTreeSHA256=tree, scope=args.scope,
                  scene=execute_history(INSTALLED, args.work, evidence, args.source_sha, scope=args.scope))
    if args.scope == 'scene-history':
        # The crash leaves a storage lease that only a restart releases, so it comes last.
        result['hostCrash'] = verify_host_crash(INSTALLED, args.work, evidence, Processes())
    require(tree_sha256(INSTALLED) == tree, 'The scene check changed the installed app')
    write(evidence / 'verified.json', result)


if __name__ == '__main__':
    main()
